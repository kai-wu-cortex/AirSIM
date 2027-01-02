package com.airsim.phonecontrol;

import android.content.Context;
import android.os.Build;
import android.os.Process;
import com.airsim.phonecontrol.XiaomiSmsPermission.State;

public final class XiaomiSmsPermissionTests {
    private static void check(boolean ok, String why) {
        if (!ok) throw new AssertionError(why);
    }

    public static void main(String[] args) {
        Context app = new Context();
        Process.uid = 1010042;
        app.pm.readSms = 0;
        check(XiaomiSmsPermission.check(app) == State.NOT_APPLICABLE, "other OEM");
        Build.MANUFACTURER = "Xiaomi";
        app.pm.securityCenterFlags = -1;
        check(XiaomiSmsPermission.check(app) == State.NOT_APPLICABLE, "AOSP on Xiaomi");
        app.pm.securityCenterFlags = 0;
        check(XiaomiSmsPermission.check(app) == State.NOT_APPLICABLE, "untrusted security center");
        app.pm.securityCenterFlags = 1;
        app.pm.readSms = -1;
        check(XiaomiSmsPermission.check(app) == State.NOT_APPLICABLE && app.ops.checks == 0,
                "READ_SMS must be granted before the Xiaomi check");
        app.pm.readSms = 0;
        Build.MANUFACTURER = "other";
        Build.BRAND = "Redmi";
        State[] expected = {State.ALLOWED, State.BLOCKED, State.BLOCKED, State.UNKNOWN, State.FOREGROUND, State.UNKNOWN};
        for (int i = 0; i < expected.length; i++) {
            app.ops.mode = i;
            State actual = XiaomiSmsPermission.check(app);
            check(actual == expected[i] && actual.limited() == (i == 1 || i == 2 || i == 4), "mode " + i);
        }
        app.ops.mode = -1;
        check(XiaomiSmsPermission.check(app) == State.UNKNOWN, "hidden API must not imply denial");
        ShizukuBridgeManager.ready = true;
        ShizukuBridgeManager.mode = 1;
        check(XiaomiSmsPermission.check(app) == State.BLOCKED && ShizukuBridgeManager.reads == 1,
                "read-only fallback");
        app.pm.readSms = -1;
        check(XiaomiSmsPermission.allowAfterConfirmation(app) == State.NOT_APPLICABLE, "READ_SMS revoked");
        app.pm.readSms = 0;
        ShizukuBridgeManager.mode = 3;
        check(XiaomiSmsPermission.allowAfterConfirmation(app) == State.UNKNOWN
                && ShizukuBridgeManager.writes == 0, "unknown mode must not write");
        ShizukuBridgeManager.mode = 2;
        check(XiaomiSmsPermission.allowAfterConfirmation(app) == State.ALLOWED
                && ShizukuBridgeManager.writes == 1, "only confirmed setting can write");
        check(XiaomiSmsPermission.allowAfterConfirmation(app) == State.ALLOWED
                && ShizukuBridgeManager.writes == 1, "already enabled");

        check(XiaomiSmsPermission.openSettings(app), "MIUI settings");
        var editor = app.attempts.get(0);
        check("miui.intent.action.APP_PERM_EDITOR".equals(editor.action)
                && "com.miui.securitycenter".equals(editor.pkg)
                && app.getPackageName().equals(editor.extras.get("extra_pkgname"))
                && Integer.valueOf(Process.uid).equals(editor.extras.get("extra_package_uid")), "MIUI target");
        app.attempts.clear();
        app.failures = 1;
        check(XiaomiSmsPermission.openSettings(app) && app.attempts.size() == 2
                && "android.settings.APPLICATION_DETAILS_SETTINGS".equals(app.attempts.get(1).action)
                && ("package:" + app.getPackageName()).equals(app.attempts.get(1).data.toString()), "settings fallback");
        app.attempts.clear();
        app.failures = 2;
        check(!XiaomiSmsPermission.openSettings(app), "manual path when both intents fail");
        System.out.println("XiaomiSmsPermissionTests passed: ROM, READ_SMS, AppOps, consent, setting intents");
    }
}
