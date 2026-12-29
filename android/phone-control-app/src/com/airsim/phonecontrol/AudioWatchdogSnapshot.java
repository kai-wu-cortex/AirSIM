package com.airsim.phonecontrol;

import java.io.IOException;
import java.util.HashMap;
import java.util.Map;

/** Observed OS flags, never an assertion that a physical speaker is acoustically silent. */
record AudioWatchdogSnapshot(boolean muted, int volume, int mode, boolean speaker, boolean pcm,
        String mediaEvidence, boolean minimumVolumePolicy, int minimumVolume, boolean requiresUnmutedCapture, boolean preservesVolume,
        boolean vendorPolicy, boolean vendorRequested, boolean isolatesLocal, boolean requiresMic, boolean microphoneMuted, int earpieceIndex, int speakerIndex) {
    static AudioWatchdogSnapshot parse(String value) throws IOException {
        Map<String, String> fields = new HashMap<>();
        for (String item : (value == null ? "" : value).trim().split("\\s+")) {
            String[] pair = item.split("=", 2);
            if (pair.length == 2) fields.put(pair[0], pair[1]);
        }
        try {
            int volume = Integer.parseInt(fields.get("volume"));
            int mode = Integer.parseInt(fields.get("mode"));
            if (volume < 0) throw new IllegalArgumentException();
            String policy = fields.get("output_policy");
            boolean echo = "minimum_with_mic_mute".equals(policy);
            boolean captureSafe = "minimum_nonzero_volume".equals(policy) || echo;
            boolean minimumPolicy = captureSafe || "minimum_volume".equals(fields.get("output_policy"));
            boolean micRequired = "isolate_local".equals(policy) || echo;
            boolean isolate = "isolate_local".equals(policy) || "output_only".equals(policy);
            int minimum = Integer.parseInt(fields.getOrDefault("minimum_volume", "-1"));
            if (minimum < -1 || minimum > 1000) throw new IllegalArgumentException();
            String evidence = java.util.List.of("pcm_handsfree", "pcm_path_id", "pcm_path_status", "pcm_lost_path", "pcm_profile", "pcm_rx_rate", "pcm_tx_rate", "pcm_tx_channels", "pcm_event", "pcm_initialized", "pcm_capture", "pcm_route",
                    "pcm_down_bytes", "pcm_down_peak", "pcm_up_bytes", "pcm_up_peak", "output_policy",
                    "output_fallback", "vendor_chip", "vendor_result", "mic_muted", "earpiece_index", "speaker_index",
                    "pcm_failure", "pcm_error_phase", "pcm_error_code", "pcm_error_class", "pcm_failure_count").stream()
                .filter(key -> fields.getOrDefault(key, "").matches("[a-zA-Z0-9_.$]{1,64}"))
                .map(key -> key + "=" + fields.get(key)).collect(java.util.stream.Collectors.joining(" "));
            return new AudioWatchdogSnapshot(bool(fields, "muted"), volume, mode,
                    bool(fields, "speaker"), bool(fields, "pcm"), evidence, minimumPolicy, minimum, captureSafe, "preserve_volume".equals(fields.get("output_policy")),
                    "vendor_rx".equals(policy), "requested".equals(fields.get("vendor_result"))
                            || "readback".equals(fields.get("vendor_result")),
                    isolate, micRequired, micRequired && bool(fields, "mic_muted"),
                    isolate ? Integer.parseInt(fields.get("earpiece_index")) : -1,
                    isolate ? Integer.parseInt(fields.get("speaker_index")) : -1);
        } catch (RuntimeException error) { throw new IOException("invalid audio snapshot", error); }
    }
    private static boolean bool(Map<String, String> fields, String key) {
        String value = fields.get(key);
        if (!"true".equals(value) && !"false".equals(value)) throw new IllegalArgumentException(key);
        return "true".equals(value);
    }
    String diagnostic() {
        return "muted=" + muted + " volume=" + volume + " mode=" + mode
                + " speaker=" + speaker + " pcm=" + pcm + " acoustic_check=unavailable " + mediaEvidence
                + (minimumVolumePolicy ? " minimum_volume=" + minimumVolume : "");
    }
    boolean targetSatisfied() {
        if (vendorPolicy) return vendorRequested; // No repeated, unobservable HAL writes on a write-only ROM.
        if (requiresMic && !microphoneMuted) return false;
        if (isolatesLocal) return earpieceIndex == 0 && speakerIndex == 0;
        if (preservesVolume) return true; // User volume is not an output-policy fault.
        return minimumVolumePolicy
                ? minimumVolume >= (requiresUnmutedCapture ? 1 : 0) && volume == minimumVolume
                    && (!requiresUnmutedCapture || !muted)
                : muted;
    }
}
