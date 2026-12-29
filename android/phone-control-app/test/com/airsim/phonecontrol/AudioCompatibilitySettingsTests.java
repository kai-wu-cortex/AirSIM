package com.airsim.phonecontrol;

import android.content.Context;
import android.os.Build;
import com.airsim.bridge.AudioRoutePlan;

public final class AudioCompatibilitySettingsTests {
    private static void check(boolean ok, String msg) { if (!ok) throw new AssertionError(msg); }

    static AudioWatchdogSnapshot sample(String extra) throws Exception {
        return AudioWatchdogSnapshot.parse("mode=2 volume=4 muted=false speaker=false pcm=true "
                + "pcm_path_id=34 pcm_path_status=stable " + extra);
    }

    public static void main(String[] args) throws Exception {
        Context context = new Context();
        var settings = new AudioCompatibilitySettings(context);
        check(settings.enabled() && settings.hint(false) == 0, "fresh APK");
        settings.observe(false, sample("mode=0"));
        settings.observe(false, sample("pcm=false"));
        check(!settings.hasLast(), "no learning outside carrier call");
        settings.observe(false, sample("pcm_path_status=probing"));
        check(settings.hasLast() && settings.hint(false) == 0, "only eligible for manual feedback");
        settings.observe(false, sample("private=excluded"));
        settings = new AudioCompatibilitySettings(context.reopen());
        check(settings.hint(false) == 34 && settings.hint(true) == 0, "restart + separate privilege channels");
        check(settings.summary().contains("16 kHz") && !settings.summary().contains("excluded"), "safe status");
        settings.feedback(false);
        check(AudioRoutePlan.decode(settings.hint(false)).demote(), "user rejection");
        settings.observe(true, sample("pcm_path_id=3"));
        check(settings.hint(true) == 3 && settings.summary().contains("Root"), "root learning");
        settings.enabled(false);
        settings.observe(true, sample("pcm_path_id=1"));
        check(settings.hint(true) == 0 && settings.hint(false) == 0, "off blocks use");
        settings.enabled(true);
        check(settings.hint(true) == 3, "off blocks mutation");
        Build.FINGERPRINT = "another_build";
        var updated = new AudioCompatibilitySettings(context.reopen());
        check(!updated.hasLast() && updated.hint(false) == 0 && updated.hint(true) == 0, "OTA invalidation");
        settings.reset();
        check(!settings.hasLast() && settings.hint(false) == 0 && settings.hint(true) == 0, "manual reset");
        System.out.println("AudioCompatibilitySettingsTests passed");
    }
}
