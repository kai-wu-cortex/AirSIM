package com.airsim.bridge;

final class BridgeStats {
    synchronized void resetAudio() {
        downlinkBytes = 0; downlinkPeak = 0; downlinkNonzeroFrames = 0; uplinkBytes = 0; uplinkPeak = 0; uplinkNonzeroFrames = 0;
    }
    private long downlinkBytes;
    private int downlinkPeak;
    private long downlinkNonzeroFrames;
    private long uplinkBytes;
    private int uplinkPeak;
    private long uplinkNonzeroFrames;
    private long rejectedClients;

    synchronized void recordDownlink(byte[] pcm, int length) {
        validatePCM(pcm, length);
        downlinkBytes += length;
        int peak = pcm16LEPeak(pcm, length);
        if (peak > 1) downlinkNonzeroFrames++;
        downlinkPeak = Math.max(downlinkPeak, peak);
    }

    synchronized void recordUplink(byte[] pcm, int length) {
        validatePCM(pcm, length);
        uplinkBytes += length;
        int peak = pcm16LEPeak(pcm, length);
        if (peak != 0) uplinkNonzeroFrames++;
        uplinkPeak = Math.max(uplinkPeak, peak);
    }

    synchronized void recordRejectedClient() {
        rejectedClients++;
    }

    synchronized Snapshot snapshot() {
        return new Snapshot(
            downlinkBytes,
            downlinkBytes / BridgeProtocol.FRAME_BYTES,
            downlinkPeak,
            downlinkNonzeroFrames,
            uplinkBytes,
            uplinkBytes / BridgeProtocol.FRAME_BYTES,
            uplinkPeak,
            uplinkNonzeroFrames,
            rejectedClients);
    }

    private static void validatePCM(byte[] pcm, int length) {
        if (length < 0 || length > pcm.length || (length & 1) != 0) {
            throw new IllegalArgumentException("PCM length must be even and within buffer");
        }
    }

    private static int pcm16LEPeak(byte[] pcm, int length) {
        int peak = 0;
        for (int offset = 0; offset < length; offset += 2) {
            int sample = (short) ((pcm[offset] & 0xff) | (pcm[offset + 1] << 8));
            int magnitude = sample == Short.MIN_VALUE ? 32768 : Math.abs(sample);
            peak = Math.max(peak, magnitude);
        }
        return peak;
    }

    record Snapshot(
        long downlinkBytes,
        long downlinkFrames,
        int downlinkPeak,
        long downlinkNonzeroFrames,
        long uplinkBytes,
        long uplinkFrames,
        int uplinkPeak,
        long uplinkNonzeroFrames,
        long rejectedClients) {
        String downlinkSignal() {
            return downlinkBytes == 0 ? "not_observed" : downlinkPeak == 0 ? "all_zero" : "observed";
        }
    }
}
