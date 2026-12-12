package com.airsim.bridge;

/** Decimate mono PCM16 to the 8 kHz wire rate. A windowed sinc suppresses aliasing
 * before decimation. The history spans reads and adds 1 ms of group delay. */
final class PCMDownlinkConverter {
    private final int factor;
    private final double[] taps;
    private final short[] history;
    private int cursor, phase;

    PCMDownlinkConverter(int factor) {
        if (factor < 2 || factor > 6) throw new IllegalArgumentException("invalid decimation ratio");
        this.factor = factor;
        int center = 8 * factor;
        taps = new double[2 * center + 1];
        history = new short[taps.length];
        double cutoff = 3400.0 / (8000 * factor);
        double sum = 0;
        for (int i = -center; i <= center; i++) {
            double sinc = i == 0 ? 2 * cutoff : Math.sin(2 * Math.PI * cutoff * i) / (Math.PI * i);
            double window = 0.54 + 0.46 * Math.cos(Math.PI * i / center);
            sum += taps[i + center] = sinc * window;
        }
        for (int i = 0; i < taps.length; i++) taps[i] /= sum;
    }

    int convert(byte[] source, int count, byte[] output) {
        if (count < 0 || count > source.length || (count & 1) != 0 || (count / 2 + phase) / factor > output.length / 2)
            throw new IllegalArgumentException("invalid downlink frame");
        int written = 0;
        for (int i = 0; i < count; i += 2) {
            history[cursor] = (short)((source[i] & 255) | (source[i+1] << 8));
            if (++cursor == history.length) cursor = 0;
            if (++phase < factor) continue;
            phase = 0;
            double sample = 0;
            int index = cursor;
            for (double tap : taps) {
                sample += tap * history[index];
                if (++index == history.length) index = 0;
            }
            int value = (int)Math.max(Short.MIN_VALUE, Math.min(Short.MAX_VALUE, Math.round(sample)));
            output[written++] = (byte)value;
            output[written++] = (byte)(value >> 8);
        }
        return written;
    }

    void clear() {
        java.util.Arrays.fill(history, (short)0);
        phase = cursor = 0;
    }
}
