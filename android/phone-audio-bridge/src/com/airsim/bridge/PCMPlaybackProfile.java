package com.airsim.bridge;

/** Session-local Telephony Tx format. Transport always carries PCM16 mono at 8 kHz. */
record PCMPlaybackProfile(int rate, int channels, int minBuffer) {
    private static final int[] RATES = {8000, 16000, 24000, 32000, 48000, 44100};
    interface BufferProbe { int bytes(int rate, int channels); }

    PCMPlaybackProfile {
        if (!has(RATES, rate) || channels < 1 || channels > 2 || minBuffer <= 0)
            throw new IllegalArgumentException("invalid playback profile");
    }

    static PCMPlaybackProfile select(boolean redmi, int[] rates, int[] counts, int[] encodings, BufferProbe probe) {
        if (redmi) {
            int rate = Redmi9PCMProfile.playbackRate(rates, counts, encodings);
            return required(rate, rate == 48000 ? 2 : 1, probe);
        }
        // Do not infer a native route from a model name or a global buffer query.
        // Incomplete OEM profiles retain the framework's original 8k conversion path.
        if (has(encodings, 2)) {
            for (int rate : RATES) {
                if (!has(rates, rate)) continue;
                for (int channels = 1; channels <= 2; channels++) {
                    if (!has(counts, channels)) continue;
                    int bytes = probe.bytes(rate, channels);
                    if (bytes > 0) return new PCMPlaybackProfile(rate, channels, bytes);
                }
            }
        }
        return required(8000, 1, probe);
    }

    static PCMPlaybackProfile required(int rate, int channels, BufferProbe probe) {
        int size = probe.bytes(rate, channels);
        if (size <= 0) throw new IllegalStateException("invalid playback format buffer");
        return new PCMPlaybackProfile(rate, channels, size);
    }

    private static boolean has(int[] values, int target) {
        if (values != null) for (int value : values) if (value == target) return true;
        return false;
    }

    boolean converted() { return rate != 8000 || channels != 1; }
    int frameBytes() { return BridgeProtocol.FRAME_BYTES * rate / 8000 * channels; }
    int bufferBytes() { return Math.max(minBuffer, frameBytes() * (converted() ? 4 : 10)); }
}
