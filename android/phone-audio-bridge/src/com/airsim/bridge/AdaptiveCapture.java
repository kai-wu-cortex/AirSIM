package com.airsim.bridge;

import android.media.AudioDeviceInfo;
import android.media.AudioRecord;
import java.io.IOException;
import java.util.LinkedHashSet;
import java.util.Map;

/** All candidates request VOICE_DOWNLINK. Never substitute a microphone or mixed capture. */
record AdaptiveCapture(AudioRecord recorder, TelephonyDownlinkProfile profile, int pinnedRate,
                       AudioEndpointLease lease) implements AutoCloseable {
    static AdaptiveCapture open(AudioRoutePlan plan, boolean redmi9, long started)
            throws IOException, InterruptedException {
        AudioDeviceInfo rx = null;
        try { rx = PhoneAudioBridge.findTelephonyDevice(true); }
        catch (IllegalStateException unavailable) {
            if (redmi9) throw unavailable;
        }
        var candidates = new LinkedHashSet<Integer>();
        // Zero denotes the usual 8 kHz framework-selected source (also works on ROMs hiding metadata).
        if (redmi9) {
            if (rx != null && Redmi9PCMProfile.supports(rx.getSampleRates(), rx.getChannelCounts(),
                    rx.getEncodings(), 8000, 1)) candidates.add(8000);
        } else {
            if (plan.pinnedRate() != 0) candidates.add(plan.pinnedRate());
            candidates.add(0);
            if (rx != null) for (int rate : new int[]{8000, 16000, 24000, 32000, 48000}) candidates.add(rate);
        }
        Exception last = null;
        for (int pin : candidates) {
            if (Thread.currentThread().isInterrupted()) throw new InterruptedException();
            try {
                int rate = pin == 0 ? 8000 : pin;
                if (pin != 0 && (rx == null || !TelephonyDownlinkProfile.supportsRate(
                        rx.getSampleRates(), rx.getChannelCounts(), rx.getEncodings(), rate))) continue;
                int min = PhoneAudioBridge.captureBuffer(rate);
                if (min <= 0) continue;
                var format = new TelephonyDownlinkProfile(rate, min);
                var recorder = PhoneAudioBridge.createAudioRecord(format.bufferBytes(), rate);
                var lease = new AudioEndpointLease(() -> {
                    if (recorder.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING) recorder.stop();
                }, recorder::release);
                boolean ready = false;
                try {
                    if (recorder.getState() != AudioRecord.STATE_INITIALIZED) continue;
                    if (pin != 0 && !recorder.setPreferredDevice(rx)) continue;
                    PhoneAudioBridge.startRecordingCompat(recorder, started);
                    if (recorder.getRecordingState() != AudioRecord.RECORDSTATE_RECORDING
                            || !PhoneAudioBridge.observeCaptureRoute(recorder)) continue;
                    ready = true;
                    return new AdaptiveCapture(recorder, format, pin, lease);
                } finally {
                    if (!ready) lease.close();
                }
            } catch (IllegalArgumentException | IllegalStateException | UnsupportedOperationException rejected) {
                last = rejected;
                PhoneAudioBridge.emit(started, "adaptive_capture", Map.of("pinned_rate", pin, "result", "rejected"));
            }
        }
        throw new IOException("VOICE_DOWNLINK AudioRecord did not start", last);
    }

    @Override public void close() { lease.close(); }
}
