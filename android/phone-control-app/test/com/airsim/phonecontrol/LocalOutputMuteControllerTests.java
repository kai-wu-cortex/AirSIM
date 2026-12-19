package com.airsim.phonecontrol;

import java.io.IOException;

public final class LocalOutputMuteControllerTests {
    public static void main(String[] args) throws Exception {
        explicitIsolationPreservesVolumeChoice();
        outputPolicySurvivesReconnectionAndRejectsLegacyPreserve();
        preserveVolumeAndDeviceSelection();
        captureCoupledDeviceNeverMutesOrUsesZeroVolume();
        captureSafeFailuresRestoreOriginalState();
        allVendorsUseCaptureSafeMinimumVolume();
        minimumVolumeIsAppliedAndRestored();
        minimumVolumePreservesExistingMuteAndRejectsIgnoredWrites();
        Platform audio = new Platform();
        LocalOutputMuteController controller = new LocalOutputMuteController(audio);
        controller.setMuted(true);
        check(audio.muted && controller.isVerifiedMuted(), "mute must be verified");
        controller.setMuted(true);
        audio.volume = 1; // OEM changed the index during the remote session.
        controller.setMuted(false);
        check(!audio.muted && audio.volume == 4, "restore the original index after repeated mute");
        check(!controller.isVerifiedMuted(), "restored status must not remain muted");

        audio.muted = true;
        int beforeAlreadyMuted = audio.changes;
        controller.setMuted(true);
        check(audio.changes > beforeAlreadyMuted,
                "a new call must reapply output mute even when an old framework flag is true");
        controller.setMuted(false);
        check(audio.muted, "pre-existing user mute must survive the call");

        audio.muted = false;
        audio.supportsMute = false;
        try { controller.setMuted(true); throw new AssertionError("ignored mute must fail visibly"); }
        catch (IOException expected) { /* unsupported OEM implementation */ }
        check(!controller.isVerifiedMuted() && !audio.muted, "no false successful mute");

        audio.supportsMute = true;
        controller.setMuted(true);
        audio.rejectRestore = true;
        try { controller.setMuted(false); throw new AssertionError("failed restoration must surface"); }
        catch (IOException expected) { /* retain the original snapshot for retry */ }
        audio.rejectRestore = false;
        controller.setMuted(false);
        check(!audio.muted && audio.volume == 4, "restore retry must retain original state");

        controller.setMuted(true);
        audio.volume = 1;
        audio.rejectVolume = true;
        try { controller.setMuted(false); throw new AssertionError("partial restore must surface"); }
        catch (IOException expected) { /* unmuted successfully, volume restoration failed */ }
        check(!audio.muted && !controller.isVerifiedMuted(), "partial restore must not claim muted");
        audio.rejectVolume = false;
        controller.setMuted(false);
        check(audio.volume == 4, "partial restoration must remain retryable");
        int changes = audio.changes;
        controller.setMuted(false);
        check(audio.changes == changes, "idle restore must not touch user audio");
        Platform volumeUnmutes = new Platform();
        volumeUnmutes.muted = true;
        volumeUnmutes.unmuteOnVolume = true;
        LocalOutputMuteController preserved = new LocalOutputMuteController(volumeUnmutes);
        preserved.setMuted(true);
        volumeUnmutes.volume = 1;
        preserved.setMuted(false);
        check(volumeUnmutes.muted && volumeUnmutes.volume == 4,
                "restoring volume must not cancel a pre-existing mute");
        System.out.println("LocalOutputMuteControllerTests passed");
    }

    private static void explicitIsolationPreservesVolumeChoice() throws Exception {
        var off = LocalOutputMuteController.Isolation.OFF;
        var output = LocalOutputMuteController.Isolation.OUTPUT;
        var full = LocalOutputMuteController.Isolation.FULL;
        for (var mode : LocalOutputMuteController.Isolation.values()) {
            check(!mode.permitsMixed(false), "no mixed route without virtual handsfree");
            check(mode.permitsMixed(true) == (mode == full), "only full isolation allows mixed");
        }
        for (String value : new String[]{null, "", "isolate", "quiet", "output_only", "isolate_local", "unknown"})
            check(LocalOutputMuteController.Isolation.fromPreference(value) == off, "never auto-enable isolation");
        for (var mode : LocalOutputMuteController.Isolation.values()) {
            check(LocalOutputMuteController.Isolation.fromPreference(mode.key) == mode, "preference round trip");
            check(mode.canSelect(false), "idle selection allowed");
            check(mode.canSelect(true) == (mode == off), "during a call only disable isolation");
        }
        for (String volume : new String[]{"auto", "minimum", "preserve"}) {
            check("output_only".equals(output.policy(volume, "realme", "RMX3888")), "output only");
            check("isolate_local".equals(full.policy(volume, "realme", "RMX3888")), "output and microphone");
            check(off.policy(volume, "realme", "RMX3888").equals(
                    LocalOutputMuteController.remotePolicy(volume, "realme", "RMX3888")), "restore user's normal policy");
        }
        check("preserve_volume".equals(off.policy("auto", "Google", "Pixel 6")), "restore device default");
    }

    private static void outputPolicySurvivesReconnectionAndRejectsLegacyPreserve() throws Exception {
        var coordinator = new PrivilegedBridgeCoordinator();
        var writes = new java.util.ArrayList<String>();
        PrivilegedBridgeCoordinator.Transport backend = new PrivilegedBridgeCoordinator.Transport() {
            public String startBridge() { return "started"; }
            public String status() { return "running"; }
            public String setLocalOutputMuted(boolean active) { throw new AssertionError("lost policy"); }
            public String setLocalOutputMuted(boolean active, String transport, String policy) {
                writes.add(active + ":" + transport + ":" + policy); return policy;
            }
        };
        coordinator.setOutputPolicy("preserve_volume");
        coordinator.connect(backend);
        check(writes.isEmpty(), "settings must not change audio outside a remote call");
        coordinator.setLocalOutputMuted(true, "voble");
        coordinator.reassertLocalOutputMuted();
        coordinator.disconnect(); coordinator.connect(backend);
        check(writes.size() == 3 && writes.stream().allMatch(v -> v.equals("true:voble:preserve_volume")),
                "intent/watchdog/reconnection must retain selected policy and transport");
        coordinator.setLocalOutputMuted(false);
        try { coordinator.reassertLocalOutputMuted(); throw new AssertionError("ended call repaired"); }
        catch (java.io.IOException expected) { }
        check(writes.get(3).equals("false:voble:preserve_volume"), "hangup lost policy");
        var legacy = new PrivilegedBridgeCoordinator.Transport() {
            public String startBridge() { return "started"; }
            public String status() { return "running"; }
            public String setLocalOutputMuted(boolean active) { throw new AssertionError("legacy fallback muted capture"); }
        };
        try { legacy.setLocalOutputMuted(true, "voble", "preserve_volume"); throw new AssertionError("unsupported preserve succeeded"); }
        catch (java.io.IOException expected) { }
    }

    private static void preserveVolumeAndDeviceSelection() throws Exception {
        check("minimum_nonzero_volume".equals(LocalOutputMuteController.remotePolicy("auto","Xiaomi","Redmi 9")), "Redmi defaults to minimum");
        check("preserve_volume".equals(LocalOutputMuteController.remotePolicy("auto","Google","Pixel 6")), "Pixel coupling");
        check("minimum_nonzero_volume".equals(LocalOutputMuteController.remotePolicy("auto","samsung","S")), "Samsung coupling");
        for (String old : new String[]{"quiet", "isolate", "output_only", "isolate_local", null}) {
            check("auto".equals(LocalOutputMuteController.normalizeSelection(old)), "retired choice migrates to auto");
            check("minimum_nonzero_volume".equals(LocalOutputMuteController.remotePolicy(old,"Xiaomi","Redmi 9")), "no hidden output isolation");
            check("preserve_volume".equals(LocalOutputMuteController.remotePolicy(old,"Google","Pixel 6")), "migration respects Pixel default");
        }
        check("minimum_nonzero_volume".equals(LocalOutputMuteController.remotePolicy("minimum","Xiaomi","Redmi 9")), "manual minimum");
        check(LocalOutputMuteController.configuredStrategy("auto", "Google", "Pixel 6")
                == LocalOutputMuteController.Strategy.PRESERVE_VOLUME, "reported Pixel 6 defaults to preserve");
        check(LocalOutputMuteController.configuredStrategy("auto", "Google", "Pixel 7")
                == LocalOutputMuteController.Strategy.MINIMUM_NONZERO_VOLUME, "do not extend Pixel 6 exception to Pixel 7");
        check("minimum_nonzero_volume".equals(LocalOutputMuteController.remotePolicy("auto"," ZHENQING ","TYH123U")),
                "keep previously observed capture-coupled manufacturer");
        check(LocalOutputMuteController.configuredStrategy("preserve", "other", "any")
                == LocalOutputMuteController.Strategy.PRESERVE_VOLUME, "manual override works on any device");
        check(LocalOutputMuteController.configuredStrategy("minimum", "Google", "Pixel 6")
                == LocalOutputMuteController.Strategy.MINIMUM_NONZERO_VOLUME, "explicit user choice wins");
        Platform audio = new Platform();
        var output = new LocalOutputMuteController(audio, LocalOutputMuteController.Strategy.PRESERVE_VOLUME);
        output.setMuted(true);
        audio.volume = 7;
        output.setMuted(true); output.setMuted(false);
        check(audio.volume == 7 && audio.changes == 0, "watchdog and hangup must preserve manual volume");
        audio.muted = true;
        output.setMuted(true); output.setMuted(false);
        check(audio.muted && audio.changes == 0, "preserve must not own user mute either");
        try { LocalOutputMuteController.wireStrategy("unknown"); throw new AssertionError("invalid policy accepted"); }
        catch (java.io.IOException expected) { }
    }

    private static void captureSafeFailuresRestoreOriginalState() throws Exception {
        Platform ignoredVolume = new Platform(); ignoredVolume.ignoreVolume = true;
        LocalOutputMuteController volume = new LocalOutputMuteController(ignoredVolume,
                LocalOutputMuteController.strategyForManufacturer(" ZHENQING "));
        try { volume.setMuted(true); throw new AssertionError("ignored capture-safe reduction must fail"); }
        catch (IOException expected) { }
        check(ignoredVolume.volume == 4 && !ignoredVolume.muted && !volume.isVerifiedMinimum(),
                "failed volume verification must roll back without claiming capture-safe success");

        Platform ignoredUnmute = new Platform(); ignoredUnmute.muted = true; ignoredUnmute.supportsMute = false;
        LocalOutputMuteController unmute = new LocalOutputMuteController(ignoredUnmute,
                LocalOutputMuteController.strategyForManufacturer("Zhenqing"));
        try { unmute.setMuted(true); throw new AssertionError("ignored capture unmute must fail"); }
        catch (IOException expected) { }
        check(ignoredUnmute.volume == 4 && ignoredUnmute.muted && !unmute.isVerifiedMinimum(),
                "failed unmute must restore the original user mute and volume");

        Platform retry = new Platform(); retry.muted = true; retry.unmuteOnVolume = true;
        LocalOutputMuteController controller = new LocalOutputMuteController(retry,
                LocalOutputMuteController.strategyForManufacturer("Zhenqing"));
        controller.setMuted(true); retry.rejectVolume = true;
        try { controller.setMuted(false); throw new AssertionError("failed restoration must surface"); }
        catch (IOException expected) { }
        retry.rejectVolume = false; controller.setMuted(false);
        check(retry.volume == 4 && retry.muted,
                "capture-safe restoration retry must restore the first snapshot and mute bit last");
    }

    private static void allVendorsUseCaptureSafeMinimumVolume() throws Exception {
        for (String vendor : new String[]{null, "", "other", "UNISOC", "samsung", "Xiaomi", "Redmi", "OPPO"}) {
            Platform audio = new Platform(); audio.minimum = 0;
            LocalOutputMuteController controller = new LocalOutputMuteController(audio,
                    LocalOutputMuteController.strategyForManufacturer(vendor));
            controller.setMuted(true);
            check(!audio.muted && audio.volume == 1,
                    vendor + " must use the lowest NONZERO index: mute/0 silences VOICE_DOWNLINK capture");
            controller.setMuted(false);
        }
    }

    private static void captureCoupledDeviceNeverMutesOrUsesZeroVolume() throws Exception {
        // This fixture models the mute/zero-volume coupling observed in the TYH123U log,
        // not a claim that all UNISOC HALs behave identically.
        for (int minimum : new int[]{0, 1, 2}) {
            for (boolean originalMuted : new boolean[]{false, true}) {
                Platform audio = new Platform(); audio.minimum = minimum; audio.muted = originalMuted;
                LocalOutputMuteController controller = new LocalOutputMuteController(audio,
                        LocalOutputMuteController.strategyForManufacturer("Zhenqing"));
                controller.setMuted(true);
                check(!audio.muted && audio.volume == (minimum == 2 ? 2 : 1),
                        "capture-coupled device must retain an unmuted, lowest nonzero voice stream");
                check(audio.policyPreparations == 0 && !controller.isVerifiedMuted(),
                        "capture-safe reduction must never apply the native mute policy");
                audio.volume = 3; audio.muted = true;
                controller.setMuted(true);
                check(!audio.muted && audio.volume == (minimum == 2 ? 2 : 1),
                        "watchdog reapply must clear mute drift, not destroy capture again");
                controller.setMuted(false);
                check(audio.volume == 4 && audio.muted == originalMuted,
                        "hangup must restore original volume and original mute after repeated reduction");
            }
        }
    }

    private static void minimumVolumeIsAppliedAndRestored() throws Exception {
        for (int minimum : new int[]{0, 1, 2}) {
            Platform audio = new Platform();
            audio.minimum = minimum;
            LocalOutputMuteController controller = new LocalOutputMuteController(audio,
                    LocalOutputMuteController.Strategy.MINIMUM_VOLUME);
            String result = controller.setMuted(true);
            check(audio.volume == minimum, "remote call must explicitly use the OS minimum, not a mute flag");
            check(controller.isVerifiedMinimum() && !controller.isVerifiedMuted(),
                    "lowest-volume verification must never be reported as verified mute");
            check(!audio.muted && audio.policyPreparations == 0,
                    "minimum-volume path must not depend on the failed native mute strategy");
            check(result.contains("minimum_volume") && result.contains("acoustic_check=unavailable"),
                    "diagnostics must distinguish reduction from physical silence");
            audio.volume = 3;
            controller.setMuted(true);
            check(audio.volume == minimum, "drift repair must reapply the minimum");
            controller.setMuted(false);
            check(audio.volume == 4 && !audio.muted && !controller.isVerifiedMinimum(),
                    "repeated reduction must preserve the first original volume for hangup/media-loss restore");
        }
    }

    private static void minimumVolumePreservesExistingMuteAndRejectsIgnoredWrites() throws Exception {
        Platform audio = new Platform();
        audio.muted = true; audio.unmuteOnVolume = true;
        LocalOutputMuteController controller = new LocalOutputMuteController(audio,
                LocalOutputMuteController.Strategy.MINIMUM_VOLUME);
        controller.setMuted(true);
        check(audio.volume == 1 && audio.muted, "positive volume writes must not cancel original user mute");
        controller.setMuted(false);
        check(audio.volume == 4 && audio.muted, "restore original volume and mute bit");
        Platform ignored = new Platform(); ignored.ignoreVolume = true;
        LocalOutputMuteController rejected = new LocalOutputMuteController(ignored,
                LocalOutputMuteController.Strategy.MINIMUM_VOLUME);
        try { rejected.setMuted(true); throw new AssertionError("ignored minimum write must be an error"); }
        catch (IOException expected) { }
        check(!rejected.isVerifiedMinimum() && ignored.volume == 4 && !ignored.muted,
                "failed reduction must roll back without claiming success");
        ignored.ignoreVolume = false;
        rejected.setMuted(true);
        ignored.rejectVolume = true;
        try { rejected.setMuted(false); throw new AssertionError("failed restore must surface"); }
        catch (IOException expected) { }
        ignored.rejectVolume = false;
        rejected.setMuted(false);
        check(ignored.volume == 4 && !ignored.muted, "failed minimum-volume restore must remain retryable");
    }

    private static void check(boolean value, String message) {
        if (!value) throw new AssertionError(message);
    }

    private static final class Platform implements LocalOutputMuteController.Backend {
        boolean muted;
        boolean supportsMute = true;
        boolean rejectRestore;
        boolean rejectVolume;
        boolean unmuteOnVolume;
        boolean ignoreVolume;
        int minimum = 1, policyPreparations;
        int volume = 4;
        int changes;
        public boolean isMuted() { return muted; }
        public int volume() { return volume; }
        public int minimumVolume() { return minimum; }
        public void prepareOutputMute(boolean originalMuted) { policyPreparations++; }
        public void setVolume(int value) throws IOException {
            if (rejectVolume) throw new IOException("volume restore temporarily unavailable");
            if (!ignoreVolume) volume = value;
            changes++;
            if (unmuteOnVolume && value > 0) muted = false;
        }
        public void setMuted(boolean value) throws IOException {
            if (!value && rejectRestore) throw new IOException("platform temporarily unavailable");
            if (supportsMute) muted = value;
            changes++;
        }
    }
}
