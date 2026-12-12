package com.airsim.bridge;

/** Linear PCM16 LE interpolation with one input sample of delay. Carry phase across
 * reads (including fractional 44.1 kHz), allocate nothing on the audio thread. */
final class PCMPlaybackConverter {
    private final int rate, channels;
    private int previous, next = 8000;
    private boolean initialized;

    PCMPlaybackConverter(PCMPlaybackProfile profile) {
        rate = profile.rate();
        channels = profile.channels();
    }

    int convert(byte[] source, int count, byte[] target) {
        long samples = (count / 2L * rate + 8000 - next) / 8000;
        if (count < 0 || count > source.length || (count & 1) != 0 || samples * 2 * channels > target.length)
            throw new IllegalArgumentException("invalid PCM frame capacity/alignment");
        int out = 0;
        for (int index = 0; index < count; index += 2) {
            int current = (short) ((source[index] & 255) | (source[index + 1] << 8));
            if (!initialized) { previous = current; initialized = true; }
            while (next <= rate) {
                int sample = previous + (int) ((long) (current - previous) * next / rate);
                for (int channel = 0; channel < channels; channel++) {
                    target[out++] = (byte) sample;
                    target[out++] = (byte) (sample >> 8);
                }
                next += 8000;
            }
            next -= rate;
            previous = current;
        }
        return out;
    }
}
