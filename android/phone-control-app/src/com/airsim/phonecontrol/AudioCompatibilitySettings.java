package com.airsim.phonecontrol;

import android.content.Context;
import android.content.SharedPreferences;
import android.os.Build;
import com.airsim.bridge.AudioRoutePlan;

/** Private Standalone settings. The bridge process never needs access to app storage. */
final class AudioCompatibilitySettings {
    private final SharedPreferences prefs;
    private final String scope;

    AudioCompatibilitySettings(Context context) {
        prefs = context.getSharedPreferences("audio_compatibility", Context.MODE_PRIVATE);
        scope = "v1-" + Build.VERSION.SDK_INT + "-" + java.util.UUID.nameUUIDFromBytes(
                (Build.FINGERPRINT + "/" + Build.HARDWARE + "/" + Build.DEVICE)
                        .getBytes(java.nio.charset.StandardCharsets.UTF_8));
    }

    boolean enabled() { return prefs.getBoolean("adaptive", true); }
    void enabled(boolean value) { prefs.edit().putBoolean("adaptive", value).apply(); }
    private static String key(boolean root) { return root ? "root" : "shizuku"; }
    private AudioRouteMemory memory(boolean root) {
        return AudioRouteMemory.read(prefs.getString(key(root), ""), scope);
    }
    int hint(boolean root) { return enabled() ? memory(root).hint() : 0; }

    void observe(boolean root, AudioWatchdogSnapshot report) {
        if (!enabled() || !report.pcm() || report.mode() != android.media.AudioManager.MODE_IN_CALL) return;
        AudioRouteMemory old = memory(root);
        AudioRouteMemory next = old.update(report.mediaEvidence());
        if (next.last() != 0 && (!next.equals(old) || root != prefs.getBoolean("last_root", false))) {
            prefs.edit().putString(key(root), next.save(scope)).putBoolean("last_root", root).apply();
        }
    }

    void reset() { prefs.edit().remove("root").remove("shizuku").remove("last_root").apply(); }

    boolean hasLast() { return memory(prefs.getBoolean("last_root", false)).last() != 0; }

    void feedback(boolean audible) {
        boolean root = prefs.getBoolean("last_root", false);
        var updated = memory(root).feedback(audible);
        if (updated.last() != 0) prefs.edit().putString(key(root), updated.save(scope)).apply();
    }

    String summary() {
        if (!enabled()) return "已使用原有音频策略。重新开启后恢复本机的适配记忆。";
        boolean root = prefs.getBoolean("last_root", false);
        AudioRouteMemory memory = memory(root);
        if (memory.last() == 0) return "根据本机通话设备选择音频路径。双向信号稳定后优先复用，系统升级后重新学习。";
        var plan = AudioRoutePlan.decode(memory.hint());
        String rx = plan.pinnedRate() > 0 ? " · 下行 " + plan.pinnedRate() / 1000 + " kHz" : "";
        String preferred = memory.hint() == 0 ? "待验证" : (plan.demote() ? "降低优先级 · " : "优先 · ") + AudioRouteMemory.label(memory.hint()) + rx;
        return (root ? "Root" : "Shizuku") + " · 上次尝试 " + AudioRouteMemory.label(memory.last()) + "\n" + preferred
                + "。音频数据正常仍需对方确认听感。";
    }
}
