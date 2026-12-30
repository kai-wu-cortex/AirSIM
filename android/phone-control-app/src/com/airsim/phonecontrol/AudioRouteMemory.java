package com.airsim.phonecontrol;

import com.airsim.bridge.AudioRoutePlan;

/**
 * A tiny per-ROM preference. Only a validated route and the last tested route survive.
 * No sound, sample counts, telephone identifiers or timestamps are stored here.
 */
record AudioRouteMemory(int hint, int last) {
    static AudioRouteMemory empty() { return new AudioRouteMemory(0, 0); }

    static boolean valid(int value) {
        return AudioRoutePlan.decode(value).tx() != AudioRoutePlan.Tx.NONE;
    }

    // A demoted (high bit set) preference may be stored, but is never a live path.
    static boolean isActivePath(long value) {
        return value > 0 && value < 128 && valid((int) value);
    }

    static String label(int id) {
        return switch (AudioRoutePlan.decode(id).tx()) {
            case SAMSUNG -> "三星 VOICE_TX";
            case DEVICE -> "通话设备";
            case NATIVE -> "备用采样格式";
            case INCALL -> "通话内播放";
            case NONE -> "尚未确定";
        };
    }

    String save(String scope) { return scope + ":" + hint + ":" + last; }

    static AudioRouteMemory read(String stored, String scope) {
        if (stored == null || stored.length() > 128) return empty();
        String[] items = stored.split(":", -1);
        if (items.length != 3 || !items[0].equals(scope)) return empty();
        try {
            int hint = Integer.parseInt(items[1]);
            int last = Integer.parseInt(items[2]);
            if ((hint != 0 && !valid(hint)) || !valid(last) || AudioRoutePlan.decode(last).demote()) return empty();
            return new AudioRouteMemory(hint, last);
        } catch (NumberFormatException ignored) { return empty(); }
    }

    AudioRouteMemory update(String evidence) {
        int path = 0, failed = 0;
        String status = "";
        for (String item : evidence.split(" ")) {
            if (item.startsWith("pcm_path_id=")) {
                try { path = Integer.parseInt(item.substring("pcm_path_id=".length())); }
                catch (NumberFormatException invalid) { return this; }
            } else if (item.startsWith("pcm_lost_path=")) {
                try { failed = Integer.parseInt(item.substring("pcm_lost_path=".length())); }
                catch (NumberFormatException invalid) { return this; }
            } else if (item.startsWith("pcm_path_status=")) status = item.substring("pcm_path_status=".length());
        }
        if (!valid(path) || AudioRoutePlan.decode(path).demote()) return this;
        // A switch can complete between two watchdog ticks. Carry the rejected route
        // until its replacement proves healthy, including short calls.
        int preference = hint;
        if (valid(failed) && failed != path && failed == hint) {
            var rejected = AudioRoutePlan.decode(failed);
            preference = AudioRoutePlan.encode(rejected.tx(), rejected.pinnedRate(), true);
        }
        var seen = new AudioRouteMemory(preference, path);
        return switch (status) {
            case "probing" -> seen;
            case "failed" -> seen.feedback(false);
            case "stable" -> {
                var previous = AudioRoutePlan.decode(hint);
                // A remote user's report of silence outranks local AudioTrack counters.
                yield previous.demote() && previous.tx() == AudioRoutePlan.decode(path).tx()
                        ? seen : seen.feedback(true);
            }
            default -> this;
        };
    }

    AudioRouteMemory feedback(boolean audible) {
        var path = AudioRoutePlan.decode(last);
        if (path.tx() == AudioRoutePlan.Tx.NONE) return this;
        return new AudioRouteMemory(AudioRoutePlan.encode(path.tx(), path.pinnedRate(), !audible), last);
    }
}
