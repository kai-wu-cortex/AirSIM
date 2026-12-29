package com.airsim.bridge;

/** Format admission only. AudioRecord initialization and Telephony Rx routing are still mandatory. */
record TelephonyDownlinkProfile(int rate, int minBuffer) {
    private static final int[] RATES = {8000, 16000, 24000, 32000, 48000};

    static TelephonyDownlinkProfile select(int[] rates, int[] channels, int[] encodings,
            java.util.function.IntUnaryOperator probe) {
        if (accepts(channels, 1) && accepts(encodings, 2)) {
            for (int rate : RATES) {
                if (!accepts(rates, rate)) continue;
                int min = probe.applyAsInt(rate);
                if (min > 0) return new TelephonyDownlinkProfile(rate, min);
            }
        }
        throw new IllegalStateException("Telephony Rx mono PCM16 unavailable");
    }

    int factor() { return rate / 8000; }
    int bufferBytes() { return Math.max(minBuffer, BridgeProtocol.FRAME_BYTES * factor() * 10); }


    static boolean supports(int[] rates, int[] channels, int[] encodings) {
        return supportsRate(rates, channels, encodings, 8000);
    }
    static boolean supportsRate(int[] rates, int[] channels, int[] encodings, int rate) {
        return accepts(rates, rate) && accepts(channels, 1) && accepts(encodings, 2);
    }
    private static boolean accepts(int[] values, int target) {
        if (values == null) return false;
        if (values.length == 0) return true; // Android: arbitrary values supported; validate by opening.
        for (int value : values) if (value == target) return true;
        return false;
    }
}
