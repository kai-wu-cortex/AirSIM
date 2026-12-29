package com.airsim.phonecontrol;

import com.airsim.bridge.AudioRoutePlan;
import static com.airsim.bridge.AudioRoutePlan.Tx.*;

public final class AudioRouteMemoryTests {
    static void check(boolean value, String label) { if (!value) throw new AssertionError(label); }

    static String stats(int seq, int downSignal, int upSignal) {
        return "{\"event\":\"pcm_stats\",\"downlink_bytes\":" + seq * 16000
                + ",\"uplink_bytes\":" + seq * 16000 + ",\"downlink_nonzero_frames\":" + downSignal
                + ",\"uplink_nonzero_frames\":" + upSignal + ",\"downlink_peak\":50,\"uplink_peak\":54}";
    }

    static String snapshot(PCMHealthEvidence health) throws Exception {
        return AudioWatchdogSnapshot.parse("mode=2 volume=2 muted=false speaker=false pcm=true " + health.snapshot()).mediaEvidence();
    }

    public static void main(String[] args) throws Exception {
        long[] clock = {0};
        var health = new PCMHealthEvidence(() -> clock[0]);
        int device = AudioRoutePlan.encode(DEVICE, 16000, false);
        String selected = "{\"event\":\"adaptive_path\",\"hint\":" + device + ",\"result\":\"selected\"}";
        String verified = "{\"event\":\"voice_tx_route_verified\"}";
        health.observe("{\"event\":\"audio_initializing\"}");
        health.observe("{\"event\":\"client_ready\"}");
        health.observe(selected);
        // Counters are cumulative. One short burst followed by all-zero writes
        // must not be remembered just because PCM byte totals keep increasing.
        var burst = new PCMHealthEvidence(() -> clock[0]);
        burst.observe("{\"event\":\"client_ready\",\"result\":\"audio_initialized\"}");
        burst.observe(selected);
        burst.observe(verified);
        for (int i = 1; i <= 5; i++) {
            clock[0] += 1000;
            burst.observe(stats(i, 20 * i, i == 1 ? 0 : 20));
        }
        check(AudioRouteMemory.empty().update(snapshot(burst)).hint() == 0, "single uplink burst is not stable");
        for (int i = 6; i <= 9; i++) {
            clock[0] += 1000;
            burst.observe(stats(i, 20 * i, 20 * i));
        }
        check(burst.snapshot().contains("pcm_path_status=stable"), "several signal windows");
        for (int i = 10; i <= 15; i++) {
            clock[0] += 1000;
            burst.observe(stats(i, 180, 20 * i));
        }
        check(burst.snapshot().contains("pcm_path_status=probing"), "new zero downlink cannot reuse previous signal");
        var memory = AudioRouteMemory.empty();
        for (int i = 1; i <= 5; i++) {
            clock[0] += 1000;
            health.observe(stats(i, 20 * i, 20 * i));
        }
        check(memory.update(snapshot(health)).hint() == 0, "hidden route never auto-learns");
        health.observe(verified);
        for (int i = 6; i <= 10; i++) {
            clock[0] += 1000;
            health.observe(stats(i, 20 * i, 100));
        }
        check(memory.update(snapshot(health)).hint() == 0, "old high peaks cannot promote silent upload");
        for (int i = 11; i <= 15; i++) {
            clock[0] += 1000;
            health.observe(stats(i, 20 * i, 20 * i));
        }
        memory = memory.update(snapshot(health));
        check(memory.hint() == device && memory.last() == device, "promote after verified traffic");
        check(memory.equals(AudioRouteMemory.read(memory.save("rom1"), "rom1")), "process restart");
        check(AudioRouteMemory.read(memory.save("rom1"), "rom2").equals(AudioRouteMemory.empty()), "ROM update");
        check(AudioRouteMemory.read("rom1:255:bad", "rom1").hint() == 0, "malformed preference ignored");
        var bad = memory.feedback(false);
        check(AudioRoutePlan.decode(bad.hint()).demote(), "manual far end failure");
        check(bad.update(snapshot(health)).hint() == bad.hint(), "counters cannot override human feedback");
        check(bad.feedback(true).hint() == device, "explicit correction");
        health.observe("{\"event\":\"voice_tx_recovery\",\"result\":\"exhausted\"}");
        health.observe("{\"event\":\"adaptive_path\",\"hint\":3,\"result\":\"selected\"}");
        var switched = memory.update(snapshot(health));
        check(switched.last() == 3 && AudioRoutePlan.decode(switched.hint()).demote(), "failed preferred writer cannot lead next call");
        check(health.snapshot().contains("pcm_tx_recovery=none"), "previous exhausted counter cleared");
        clock[0] += 5000;
        check(AudioRouteMemory.empty().update(snapshot(health)).hint() == 0, "stale evidence rejected");
        health.observe(selected);
        health.observe(verified);
        health.observe(stats(16, 320, 320));
        check(AudioRouteMemory.empty().update(snapshot(health)).hint() == 0, "new path requires fresh evidence");
        health.observe("{\"event\":\"adaptive_path\",\"hint\":" + device + ",\"result\":\"exhausted\"}");
        check(AudioRoutePlan.decode(memory.update(snapshot(health)).hint()).demote(), "exhausted candidate demoted");
        health.observe("{\"event\":\"client_closed\"}");
        check(AudioRouteMemory.empty().update(snapshot(health)).last() == 0, "closed session");
        health.observe("{\"event\":\"client_ready\"}");
        health.observe("{\"event\":\"adaptive_path\",\"hint\":255,\"result\":\"selected\"}");
        check(AudioRouteMemory.empty().update(snapshot(health)).last() == 0, "invalid path ignored");
        System.out.println("AudioRouteMemoryTests passed");
    }
}
