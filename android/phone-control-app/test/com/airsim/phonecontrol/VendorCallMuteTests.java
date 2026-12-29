package com.airsim.phonecontrol;

import java.io.IOException;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.List;
import static com.airsim.phonecontrol.VendorCallMute.Family.*;

public final class VendorCallMuteTests {
    private static void check(boolean ok, String msg) { if (!ok) throw new AssertionError(msg); }

    static class Fake implements VendorCallMute.Api {
        String value;
        final List<String> writes = new ArrayList<>();
        boolean reject;
        Fake(String value) { this.value = value; }
        public String read(String key) { return value; }
        public void write(String command) throws Exception {
            writes.add(command);
            if (reject) return;
            if (!value.isEmpty()) value = command;
        }
    }

    public static void main(String[] args) throws Exception {
        check(VendorCallMute.detect("Samsung", "Qualcomm", "qcom", "kalama") == SAMSUNG_QCOM, "Samsung Qualcomm");
        check(VendorCallMute.detect("SAMSUNG", "", "exynos2100", "") == EXYNOS, "Exynos");
        check(VendorCallMute.detect("Samsung", "", "mt6768", "") == MTK, "Samsung MTK");
        check(VendorCallMute.detect("Xiaomi", "MediaTek", "", "") == MTK, "MediaTek");
        check(VendorCallMute.detect("OnePlus", "", "qcom", "") == QCOM, "generic Qualcomm");
        check(VendorCallMute.detect("Samsung", "", "", "") == UNKNOWN, "brand alone unsafe");
        check(VendorCallMute.detect("Google", "Google", "gs101", "oriole") == UNKNOWN, "Pixel");
        check(VendorCallMute.detect("Samsung", "Qualcomm", "exynos", "") == UNKNOWN, "conflicting chipset");
        var store = new LocalAudioIsolationController.MemoryStore();
        for (var family : List.of(SAMSUNG_QCOM, EXYNOS, MTK)) {
            Fake fake = new Fake("");
            var owner = new LocalAudioIsolationController(new VendorCallMute(family, fake), store);
            String result = owner.setIsolated(true, false);
            check(!owner.verified() && result.contains("vendor_result=requested"), "write-only is not verified");
            check(store.read() != null && !store.read().controlsMic(), "before-image");
            owner.setIsolated(true, false);
            check(fake.writes.size() == 1, "refresh must not keep writing to HAL");
            owner.setIsolated(false);
            String on = switch (family) {
                case SAMSUNG_QCOM -> "device_mute=true;direction=rx";
                case EXYNOS -> "l_voice_rx_control_mode=1";
                default -> "Set_SpeechCall_DL_Mute=1";
            };
            String off = on.replace("true", "false").replace("=1", "=0");
            check(fake.writes.equals(List.of(on, off)) && store.read() == null, "OEM release pair");
        }
        VendorCallMute.Api denied = new VendorCallMute.Api() {
            public String read(String key) { return ""; }
            public void write(String command) { throw new SecurityException("no audio permission"); }
        };
        var refused = new LocalAudioIsolationController(new VendorCallMute(MTK, denied), store);
        try { refused.setIsolated(true, false); throw new AssertionError("permission rejection accepted"); }
        catch (SecurityException expected) {}
        check(!refused.pendingRestore() && store.read() == null, "explicit permission failure cannot leave pending work");
        Fake ignored = new Fake("Set_SpeechCall_DL_Mute=0");
        ignored.reject = true;
        var owner = new LocalAudioIsolationController(new VendorCallMute(MTK, ignored), store);
        try { owner.setIsolated(true, false); throw new AssertionError("ignored command accepted"); }
        catch (IOException expected) {}
        check(!owner.pendingRestore() && store.read() == null, "rollback rejected operation");
        Fake original = new Fake("Set_SpeechCall_DL_Mute=1");
        owner = new LocalAudioIsolationController(new VendorCallMute(MTK, original), store);
        owner.setIsolated(true, false);
        owner.setIsolated(false);
        check(original.writes.isEmpty(), "pre-existing mute must not be changed");
        for (var family : List.of(QCOM, UNKNOWN)) {
            Fake noReadback = new Fake("");
            owner = new LocalAudioIsolationController(new VendorCallMute(family, noReadback), store);
            try { owner.setIsolated(true, false); throw new AssertionError("unknown hardware written"); }
            catch (IOException expected) {}
            check(noReadback.writes.isEmpty() && !owner.pendingRestore(), "no blind write");
        }
        Fake exposed = new Fake("device_mute=false;direction=rx");
        var directory = Files.createTempDirectory("airsim-audio-test");
        var path = directory.resolve("journal");
        try {
            var journal = new IsolationRecoveryJournal(path, "one");
            owner = new LocalAudioIsolationController(new VendorCallMute(QCOM, exposed), journal);
            owner.setIsolated(true, false);
            check(owner.verified() && exposed.value.contains("true"), "positive readback");
            try {
                new LocalAudioIsolationController(new VendorCallMute(MTK, exposed), journal);
                throw new AssertionError("journal migrated to another SoC");
            } catch (IOException expected) {}
            var recovery = new LocalAudioIsolationController(new VendorCallMute(QCOM, exposed), journal);
            exposed.reject = true;
            try { recovery.setIsolated(false); throw new AssertionError("failed release lost snapshot"); }
            catch (IOException expected) {}
            check(recovery.restoring() && journal.read() != null, "retain before-image on failed restore");
            exposed.reject = false;
            recovery.setIsolated(false);
            check(journal.read() == null && exposed.value.equals("device_mute=false;direction=rx"), "same-boot restore");
        } finally { Files.deleteIfExists(path); Files.deleteIfExists(directory); }
        System.out.println("VendorCallMuteTests passed");
    }
}
