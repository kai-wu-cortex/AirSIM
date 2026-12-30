package com.airsim.phonecontrol;

public final class PCMHealthEvidenceTests {
    public static void main(String[] args) {
        startupFailureSurvivesCloseAndRetryUntilReady();
        long[] time = {100};
        var tx = new PCMHealthEvidence(() -> time[0]);
        tx.observe("{\"event\":\"client_ready\"}");
        tx.observe("{\"event\":\"pcm_stats\",\"uplink_bytes\":16000,\"uplink_nonzero_frames\":1,\"uplink_peak\":1200}");
        time[0] += 5000;
        tx.observe("{\"event\":\"pcm_stats\",\"uplink_bytes\":96000,\"uplink_nonzero_frames\":1,\"uplink_peak\":1200}");
        check(tx.snapshot().contains("pcm_up_silent_ms=5000"), "old peak masked current silence");
        tx.observe("{\"event\":\"voice_tx_recovery\",\"result\":\"exhausted\",\"error_code\":\"playback_write_stalled\"}");
        check(tx.snapshot().contains("pcm_tx_recovery=exhausted") && tx.snapshot().contains("pcm_initialized=true"),
                "TX fault destroyed RX evidence");
        tx.observe("{\"event\":\"voice_tx_recovery\",\"result\":\"recovered\"}");
        tx.observe("{\"event\":\"pcm_stats\",\"uplink_bytes\":96320,\"uplink_nonzero_frames\":2}");
        check(tx.snapshot().contains("pcm_up_silent_ms=0") && tx.snapshot().contains("pcm_tx_recovery=recovered"),
                "fresh signal did not recover");
        tx.observe("{\"event\":\"audio_initializing\"}");
        check(tx.snapshot().contains("pcm_up_silent_ms=-1") && tx.snapshot().contains("pcm_tx_recovery=none"),
                "prior TX state leaked into a new session");
        var profiles = new PCMHealthEvidence();
        profiles.observe("{\"event\":\"handsfree\",\"result\":\"permission\"}");
        profiles.observe("{\"event\":\"audio_initializing\"}");
        check(profiles.snapshot().contains("pcm_handsfree=permission"), "reason lost on PCM fallback");
        profiles.observe("{\"event\":\"handsfree\",\"result\":\"private_error\"}");
        check(!profiles.snapshot().contains("private_error"), "arbitrary redirect reason leaked");
        profiles.observe("{\"event\":\"handsfree\",\"result\":\"active\"}");
        profiles.observe("{\"event\":\"audio_profile\",\"profile\":\"call_redirect\"}");
        check(profiles.snapshot().contains("pcm_profile=call_redirect"), "redirection not observed");
        profiles.observe("{\"event\":\"audio_profile\",\"profile\":\"redirect_rx_standard_tx\",\"capture_rate\":8000,\"playback_rate\":48000,\"playback_channels\":2}");
        check(profiles.snapshot().contains("pcm_rx_rate=8000 pcm_tx_rate=48000 pcm_tx_channels=2 pcm_profile=redirect_rx_standard_tx"),
                "mixed route and negotiated Tx format missing");
        profiles.observe("{\"event\":\"handsfree\",\"result\":\"tx_route\"}");
        profiles.observe("{\"event\":\"audio_initializing\"}");
        check(profiles.snapshot().contains("pcm_handsfree=tx_route") && profiles.snapshot().contains("pcm_profile=unknown"),
                "failed Tx binding must survive fallback without reporting active mixed audio");
        profiles.reset();
        check(profiles.snapshot().contains("pcm_handsfree=off"), "stale redirect evidence");
        profiles.observe("{\"event\":\"audio_profile\",\"profile\":\"adaptive_tx\",\"capture_rate\":16000,\"playback_rate\":44100,\"playback_channels\":2}");
        check(profiles.snapshot().contains("pcm_rx_rate=16000 pcm_tx_rate=44100 pcm_tx_channels=2 pcm_profile=adaptive_tx"), "format evidence missing");
        profiles.observe("{\"event\":\"audio_initializing\"}");
        check(profiles.snapshot().contains("pcm_rx_rate=unknown pcm_tx_rate=unknown"), "format reused across sessions");
        PCMHealthEvidence health = new PCMHealthEvidence();
        health.observe("{\"event\":\"client_ready\",\"result\":\"audio_initialized\"}");
        health.observe("{\"event\":\"pcm_stats\",\"downlink_bytes\":320,\"downlink_peak\":0,\"uplink_bytes\":640,\"uplink_peak\":900,\"number\":\"private\",\"secret\":\"secret-value\"}");
        String silent = health.snapshot();
        check(silent.contains("pcm_capture=all_zero"), "zero PCM incorrectly reported as usable capture");
        check(silent.contains("pcm_route=unverified"), "handshake is not route verification");
        check(!silent.contains("private") && !silent.contains("secret"), "private values entered TXT diagnostics");
        health.observe("{\"event\":\"pcm_stats\",\"downlink_bytes\":30720,\"downlink_peak\":1}");
        check(health.snapshot().contains("pcm_capture=near_zero"),
                "peak 1 quantization noise must not be presented as usable downlink evidence");
        health.observe("{\"event\":\"pcm_stats\",\"downlink_bytes\":216960,\"downlink_peak\":6280}");
        check(health.snapshot().contains("pcm_capture=observed"), "nonzero amplitude evidence must remain visible");
        health.observe("{\"event\":\"voice_tx_route_verified\"}");
        check(health.snapshot().contains("pcm_route=verified"), "observed route verification missing");
        health.observe("{\"event\":\"audio_initialized\"}");
        check(health.snapshot().contains("pcm_capture=not_observed"), "new call retained old capture evidence");
        check(health.snapshot().contains("pcm_route=unverified"), "new call retained old route verification");
        health.observe("{\"event\":\"session_error\",\"error_message\":\"private exception\"}");
        check(health.snapshot().contains("pcm_event=session_error"), "initialization failure missing");
        health.observe("unstructured stack trace with private data");
        check(!health.snapshot().contains("private"), "unknown log was persisted");
        System.out.println("PCM health evidence tests passed");
    }
    private static void startupFailureSurvivesCloseAndRetryUntilReady() {
        PCMHealthEvidence health = new PCMHealthEvidence();
        health.observe("{\"event\":\"session_error\",\"error_phase\":\"create_capture\","
                + "\"error_code\":\"permission_denied\",\"error_class\":\"SecurityException\","
                + "\"error_message\":\"token=private-value phone=12345678901\"}");
        health.observe("{\"event\":\"client_closed\",\"downlink_bytes\":0,\"uplink_bytes\":0}");
        String closed = health.snapshot();
        check(closed.contains("pcm_failure=session_error") && closed.contains("pcm_error_phase=create_capture")
                && closed.contains("pcm_error_code=permission_denied")
                && closed.contains("pcm_error_class=SecurityException"),
                "client_closed erased the actual audio startup failure needed to diagnose Huawei resets");
        check(!closed.contains("private") && !closed.contains("12345678901") && !closed.contains("token"),
                "failure export must never include arbitrary native error messages");
        try {
            String exported = AudioWatchdogSnapshot.parse("muted=false volume=4 mode=2 speaker=false pcm=true " + closed).diagnostic();
            check(exported.contains("pcm_error_code=permission_denied") && exported.contains("pcm_error_phase=create_capture"),
                    "final Watchdog TXT dropped the retained native failure at the Binder snapshot boundary");
        } catch (java.io.IOException error) { throw new AssertionError(error); }
        health.observe("{\"event\":\"audio_initializing\"}");
        health.observe("{\"event\":\"audio_initialized\"}");
        check(health.snapshot().contains("pcm_error_code=permission_denied"),
                "resource initialization alone does not prove a failed route has recovered");
        health.observe("{\"event\":\"client_ready\"}");
        check(!health.snapshot().contains("pcm_error_code=permission_denied"),
                "successful audio READY must clear the earlier failure, not mislabel the new session");
        health.observe("{\"event\":\"session_error\",\"error_phase\":\"private=secret\",\"error_code\":\"12345678901\","
                + "\"error_class\":\"https://private.example\",\"error_message\":\"private-value\"}");
        check(!health.snapshot().contains("secret") && !health.snapshot().contains("12345678901")
                && !health.snapshot().contains("private"), "malformed diagnostic labels leaked private error text");
        health.reset();
        check(health.snapshot().contains("pcm_failure=none") && health.snapshot().contains("pcm_failure_count=0"),
                "helper process restart retained a previous process failure");
    }
    private static void check(boolean value, String message) { if (!value) throw new AssertionError(message); }
}
