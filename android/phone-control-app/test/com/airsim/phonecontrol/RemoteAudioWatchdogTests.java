package com.airsim.phonecontrol;

import java.util.ArrayList;
import java.util.List;

public final class RemoteAudioWatchdogTests {
    public static void main(String[] args) throws Exception {
        preserveVolumeNeverTriggersVolumeRepair();
        captureSafeTargetRequiresUnmutedPositiveVolume();
        echoPolicyChecksActualMicAndRepairsDrift();
        captureSafeWatchdogRepairsWithoutRemutingCapture();
        minimumVolumeTargetIsNotMistakenForUnmutedDrift();
        RemoteCallAudioScope scope = new RemoteCallAudioScope();
        Object owner = new Object();
        check(!scope.owns(java.util.List.of("call-a")), "PCM alone is not proof of native call ownership");
        scope.bind(owner, "call-a");
        check(scope.owns(java.util.List.of("call-a")), "confirmed remote control binds this native call");
        check(!scope.owns(java.util.List.of("call-a", "call-b")), "multiple calls are ambiguous");
        check(!scope.owns(java.util.List.of("call-b")), "stale PCM may never claim the next ordinary call");
        Object replacement = new Object();
        scope.bind(replacement, "call-b");
        scope.release(owner);
        check(scope.owns(java.util.List.of("call-b")), "old cleanup cannot remove replacement call ownership");
        scope.release(replacement);
        check(!scope.owns(java.util.List.of("call-b")), "closed remote media must not own any call");
        Platform platform = new Platform();
        List<String> log = new ArrayList<>();
        RemoteAudioWatchdog watchdog = new RemoteAudioWatchdog(platform, log::add);
        watchdog.tick(0, () -> false);
        check(platform.reads == 0 && platform.repairs == 0, "ordinary calls must never be touched");
        watchdog.tick(1, () -> true);
        check(platform.repairs == 0, "one unmuted sample must not trigger repair");
        watchdog.tick(2001, () -> true);
        check(platform.repairs == 1 && platform.muted, "repair and re-probe actual mute drift");
        check(log.stream().anyMatch(value -> value.contains("verified_muted=true")), "verified snapshot must be logged");
        platform.muted = false;
        platform.ignoreRepair = true;
        for (long now = 4001; now < 180001; now += 2000) watchdog.tick(now, () -> true);
        check(platform.repairs == 3, "repair budget must not reset after a successful repair or loop forever");
        check(log.stream().anyMatch(value -> value.contains("budget_exhausted")), "persistent failure must be visible");
        platform.muted = false;
        Platform cancelled = new Platform();
        RemoteAudioWatchdog stale = new RemoteAudioWatchdog(cancelled, log::add);
        stale.tick(0, () -> true);
        stale.tick(2000, () -> cancelled.reads < 2);
        check(cancelled.repairs == 0, "ending a call during probe must cancel repair");
        Platform unavailable = new Platform();
        unavailable.unavailable = true;
        RemoteAudioWatchdog unknown = new RemoteAudioWatchdog(unavailable, log::add);
        unknown.tick(0, () -> true);
        check(unavailable.repairs == 0 && unavailable.reconnects == 1, "unknown state may reconnect but must not claim mute");
        check(log.stream().anyMatch(value -> value.contains("state=unknown")), "probe failures are unknown, never verified");
        Platform noPCM = new Platform(); noPCM.pcm = false;
        RemoteAudioWatchdog noBridge = new RemoteAudioWatchdog(noPCM, log::add);
        noBridge.tick(0, () -> true); noBridge.tick(2000, () -> true);
        check(noPCM.repairs == 0, "missing PCM bridge cannot be repaired by blindly muting");
        for (String invalid : new String[]{"", "muted=false volume=4", "muted=unknown volume=4 mode=2 speaker=false pcm=true"}) {
            try { AudioWatchdogSnapshot.parse(invalid); throw new AssertionError("malformed state accepted"); }
            catch (java.io.IOException expected) { }
        }
        String report = AudioWatchdogReport.compose("0.9.7.1 (84)", 30, "fixture", "test model", String.join("\n", log));
        String media = AudioWatchdogSnapshot.parse("muted=true volume=4 mode=2 speaker=false pcm=true "
                + "pcm_event=pcm_stats pcm_capture=all_zero pcm_route=unverified secret=never-export").diagnostic();
        check(media.contains("pcm_capture=all_zero") && media.contains("pcm_route=unverified")
                && !media.contains("secret") && !media.contains("never-export"),
                "watchdog TXT must retain only whitelisted PCM evidence");
        check(report.contains("VERBOSE") && report.contains("acoustic_check=unavailable")
                && report.contains("budget_exhausted"), "TXT must include evidence and limitations");
        System.out.println("RemoteAudioWatchdogTests passed");
    }
    private static void echoPolicyChecksActualMicAndRepairsDrift() throws Exception {
        String base = "muted=false volume=1 mode=2 speaker=false pcm=true output_policy=minimum_with_mic_mute minimum_volume=1";
        for (String missing : new String[]{"", " mic_muted=unknown"}) {
            try { AudioWatchdogSnapshot.parse(base + missing); throw new AssertionError("unverified microphone accepted"); }
            catch (java.io.IOException expected) { }
        }
        check(!AudioWatchdogSnapshot.parse(base.replace("muted=false", "muted=true") + " mic_muted=true").targetSatisfied(),
                "stream-wide mute can break remote capture");
        int[] repairs = {0};
        var logs = new ArrayList<String>();
        var watchdog = new RemoteAudioWatchdog(new RemoteAudioWatchdog.Backend() {
            public AudioWatchdogSnapshot probe() throws Exception {
                return AudioWatchdogSnapshot.parse(base + " mic_muted=" + (repairs[0] > 0));
            }
            public void repair(int step) { repairs[0]++; }
            public void reconnect() { throw new AssertionError("mic drift must not reconnect PCM"); }
        }, logs::add);
        watchdog.tick(0, () -> true);
        check(repairs[0] == 0, "first mic sample triggered repair");
        watchdog.tick(2_000, () -> true);
        watchdog.tick(4_000, () -> true);
        check(repairs[0] == 1 && logs.stream().anyMatch(line -> line.contains("action=recheck")
                && line.contains("mic_muted=true") && line.contains("verified_minimum=true")),
                "mic drift was not repaired and verified");
    }
    private static void preserveVolumeNeverTriggersVolumeRepair() throws Exception {
        var monitor = new RemoteAudioWatchdog(new RemoteAudioWatchdog.Backend() {
            int sample;
            public AudioWatchdogSnapshot probe() throws Exception {
                return AudioWatchdogSnapshot.parse("muted=" + (++sample % 2 == 0)
                        + " volume=" + sample % 8 + " mode=2 speaker=false pcm=true output_policy=preserve_volume");
            }
            public void repair(int step) { throw new AssertionError("user volume is not drift"); }
            public void reconnect() { throw new AssertionError("healthy preserved policy cannot reconnect"); }
        }, value -> {});
        for (long now = 0; now < 180000; now += 2000) monitor.tick(now, () -> true);
    }

    private static void captureSafeWatchdogRepairsWithoutRemutingCapture() throws Exception {
        int[] volume = {4}, repairs = {0}; boolean[] muted = {false};
        LocalOutputMuteController output = new LocalOutputMuteController(new LocalOutputMuteController.Backend() {
            public int volume() { return volume[0]; }
            public int minimumVolume() { return 0; }
            public boolean isMuted() { return muted[0]; }
            public void setVolume(int value) { volume[0] = value; }
            public void setMuted(boolean value) { muted[0] = value; }
        }, LocalOutputMuteController.strategyForManufacturer("Zhenqing"));
        output.setMuted(true);
        RemoteAudioWatchdog monitor = new RemoteAudioWatchdog(new RemoteAudioWatchdog.Backend() {
            public AudioWatchdogSnapshot probe() throws Exception {
                return AudioWatchdogSnapshot.parse("muted=" + muted[0] + " volume=" + volume[0]
                    + " mode=2 speaker=false pcm=true output_policy=" + output.policyName()
                    + " minimum_volume=" + output.targetMinimumVolume());
            }
            public void repair(int step) throws Exception { repairs[0]++; output.setMuted(true); }
            public void reconnect() { throw new AssertionError("valid audio snapshot must not reconnect"); }
        }, ignored -> {});
        monitor.tick(0, () -> true); monitor.tick(2000, () -> true);
        check(repairs[0] == 0 && !muted[0], "healthy capture-safe output must remain unmuted");
        muted[0] = true;
        monitor.tick(4000, () -> true); monitor.tick(6000, () -> true);
        check(repairs[0] == 1 && !muted[0] && volume[0] == 1,
                "watchdog must repair mute drift by unmuting at nonzero minimum");
        output.setMuted(false);
        check(volume[0] == 4 && !muted[0], "watchdog repair must not overwrite restoration snapshot");
    }
    private static void captureSafeTargetRequiresUnmutedPositiveVolume() throws Exception {
        String suffix = " mode=2 speaker=false pcm=true output_policy=minimum_nonzero_volume minimum_volume=1";
        check(AudioWatchdogSnapshot.parse("muted=false volume=1" + suffix).targetSatisfied(),
                "unmuted lowest nonzero output must not be repaired back into mute");
        check(!AudioWatchdogSnapshot.parse("muted=true volume=1" + suffix).targetSatisfied(),
                "matching volume with a muted capture stream is still drift");
        check(!AudioWatchdogSnapshot.parse("muted=false volume=4" + suffix).targetSatisfied(),
                "loud output must still be reduced");
        check(!AudioWatchdogSnapshot.parse("muted=false volume=0" + suffix).targetSatisfied(),
                "zero volume must never satisfy capture-safe output");
        check(!AudioWatchdogSnapshot.parse("muted=false volume=0 mode=2 speaker=false pcm=true "
                + "output_policy=minimum_nonzero_volume minimum_volume=0").targetSatisfied(),
                "malformed zero target must not validate as capture-safe");
    }
    private static void minimumVolumeTargetIsNotMistakenForUnmutedDrift() throws Exception {
        int[] volume = {1}, repairs = {0};
        List<String> logs = new ArrayList<>();
        RemoteAudioWatchdog monitor = new RemoteAudioWatchdog(new RemoteAudioWatchdog.Backend() {
            public AudioWatchdogSnapshot probe() throws Exception {
                return AudioWatchdogSnapshot.parse("muted=false volume=" + volume[0]
                    + " mode=2 speaker=false pcm=true output_policy=minimum_volume minimum_volume=1");
            }
            public void repair(int step) { repairs[0]++; volume[0] = 1; }
            public void reconnect() { throw new AssertionError("valid minimum snapshot must not rebind"); }
        }, logs::add);
        monitor.tick(0, () -> true); monitor.tick(2000, () -> true);
        check(repairs[0] == 0, "minimum volume is the intended target, not failed mute requiring repair");
        volume[0] = 4;
        monitor.tick(4000, () -> true); monitor.tick(6000, () -> true);
        check(repairs[0] == 1 && volume[0] == 1, "actual volume drift must reapply and verify the minimum");
        check(logs.stream().anyMatch(v -> v.contains("verified_minimum=true") && v.contains("verified_muted=false")),
                "minimum success must not claim physical or framework mute");
        check(logs.stream().anyMatch(v -> v.contains("minimum_volume=1") && v.contains("output_policy=minimum_volume")),
                "TXT needs the intended policy and actual target");
    }
    private static void check(boolean value, String message) {
        if (!value) throw new AssertionError(message);
    }
    private static final class Platform implements RemoteAudioWatchdog.Backend {
        boolean muted, ignoreRepair, unavailable;
        boolean pcm = true;
        int reads, repairs, reconnects;
        public AudioWatchdogSnapshot probe() throws Exception {
            reads++;
            if (unavailable) throw new java.io.IOException("binder unavailable");
            return AudioWatchdogSnapshot.parse("muted=" + muted + " volume=4 mode=2 speaker=false pcm=" + pcm);
        }
        public void repair(int step) { repairs++; if (!ignoreRepair) muted = true; }
        public void reconnect() { reconnects++; }
    }
}
