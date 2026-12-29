package com.airsim.phonecontrol;

import java.io.IOException;
import java.util.Locale;

/** Private, fixed Rx controls only. Never mute the global microphone, TX or the call stream. */
final class VendorCallMute {
    enum Family {
        UNKNOWN("", false),
        MTK("Set_SpeechCall_DL_Mute", true),
        EXYNOS("l_voice_rx_control_mode", true),
        SAMSUNG_QCOM("device_mute", true),
        QCOM("device_mute", false);

        final String key;
        final boolean writeOnlyAllowed;
        Family(String key, boolean writeOnlyAllowed) {
            this.key = key;
            this.writeOnlyAllowed = writeOnlyAllowed;
        }
        String command(boolean muted) {
            return switch (this) {
                case SAMSUNG_QCOM, QCOM -> "device_mute=" + muted + ";direction=rx";
                case MTK, EXYNOS -> key + (muted ? "=1" : "=0");
                case UNKNOWN -> throw new IllegalStateException("no vendor Rx control");
            };
        }
    }
    enum Before { OFF, ON, WRITE_ONLY }
    record State(Family family, Before before) {
        State {
            if (family == null || family == Family.UNKNOWN || before == null
                    || (before == Before.WRITE_ONLY && !family.writeOnlyAllowed))
                throw new IllegalArgumentException("invalid vendor state");
        }
    }

    interface Api {
        String read(String key) throws Exception;
        void write(String command) throws Exception;
    }

    static Family detect(String maker, String soc, String hardware, String board) {
        String chips = (soc + " " + hardware + " " + board).toLowerCase(Locale.ROOT);
        boolean samsung = "samsung".equalsIgnoreCase(maker);
        boolean qualcomm = chips.contains("qualcomm") || chips.contains("qcom")
                || chips.matches(".*\\b(?:msm|sdm|sm)\\d{4}\\w*.*");
        boolean mtk = chips.contains("mediatek") || chips.matches(".*\\bmt\\d{4}\\w*.*");
        boolean exynos = chips.contains("exynos") || chips.contains("universal")
                || chips.matches(".*\\bs5e\\d{4}\\w*.*");
        if ((qualcomm ? 1 : 0) + (mtk ? 1 : 0) + (exynos ? 1 : 0) != 1) return Family.UNKNOWN;
        if (mtk) return Family.MTK;
        if (qualcomm) return samsung ? Family.SAMSUNG_QCOM : Family.QCOM;
        return samsung ? Family.EXYNOS : Family.UNKNOWN;
    }

    private final Family family;
    private final Api api;
    private boolean writeDenied;

    VendorCallMute(Family family, Api api) {
        this.family = family;
        this.api = api;
    }

    String name() { return family.name().toLowerCase(Locale.ROOT); }

    State snapshot() throws Exception {
        if (family == Family.UNKNOWN) throw new IOException("unknown audio chipset");
        Before before = read();
        if (before == Before.WRITE_ONLY && !family.writeOnlyAllowed) throw new IOException("unconfirmed vendor key");
        return new State(family, before);
    }

    void validate(State state) throws IOException {
        if (state == null || state.family() != family) throw new IOException("incompatible audio restore target");
    }

    private Before read() throws Exception { return parse(api.read(family.key)); }

    /** The snapshot caller already runs on the single bounded audio worker. Do not enqueue a nested read. */
    String readback(java.util.function.Function<String, String> query) {
        try { return parse(query.apply(family.key)) == Before.ON ? "readback" : "lost"; }
        catch (IOException | RuntimeException unavailable) { return "unavailable"; }
    }

    private Before parse(String response) throws IOException {
        if (response == null || response.trim().isEmpty()) return Before.WRITE_ONLY;
        if (response.length() > 256) throw new IOException("invalid vendor readback");
        Before result = null;
        for (String field : response.split(";")) {
            String pair = field.trim();
            if (pair.isEmpty()) continue;
            if ("device_mute".equals(family.key) && "direction=rx".equals(pair)) continue;
            if (result != null || !pair.startsWith(family.key + "=")) throw new IOException("unexpected vendor field");
            result = switch (pair.substring(family.key.length() + 1)) {
                case "1", "true" -> Before.ON;
                case "0", "false" -> Before.OFF;
                default -> throw new IOException("unsupported vendor value");
            };
        }
        if (result == null) throw new IOException("vendor key unavailable");
        return result;
    }

    boolean apply(State state) throws Exception {
        validate(state);
        if (state.before() == Before.ON) return true;
        try { api.write(family.command(true)); }
        catch (SecurityException rejected) {
            // Android rejected the write before dispatch. Do not wait forever for an equally forbidden reset.
            writeDenied = true;
            throw rejected;
        }
        if (state.before() == Before.WRITE_ONLY) return false;
        if (read() != Before.ON) throw new IOException("vendor Rx mute rejected");
        return true;
    }

    void restore(State state) throws Exception {
        validate(state);
        if (state.before() == Before.ON || writeDenied) return;
        api.write(family.command(false));
        if (state.before() != Before.WRITE_ONLY && read() != Before.OFF)
            throw new IOException("vendor Rx restore rejected");
    }
}
