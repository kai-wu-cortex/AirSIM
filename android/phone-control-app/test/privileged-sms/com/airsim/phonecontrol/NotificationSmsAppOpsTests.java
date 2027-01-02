package com.airsim.phonecontrol;

import android.content.Context;
import android.os.Binder;
import android.os.Build;
import android.os.Parcel;
import android.os.Process;
import java.io.IOException;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.List;

public final class NotificationSmsAppOpsTests {
    private static final String PACKAGE = "com.airsim.phonecontrol.standalone";
    private static int checks;

    public static void main(String[] args) throws Exception {
        outputs();
        commands();
        binder();
        System.out.println("Xiaomi notification SMS AppOps passed: " + checks + " checks (mock commands only)");
    }

    private static void outputs() {
        check(NotificationSmsAppOps.isXiaomi("XIAOMI", null), "manufacturer");
        check(NotificationSmsAppOps.isXiaomi("", "POCO"), "POCO");
        check(NotificationSmsAppOps.isXiaomi(null, "redmi"), "Redmi");
        check(!NotificationSmsAppOps.isXiaomi("xiaomitest", "other"), "exact match");
        String[] entries = {"MIUIOP(10018): allow; time=+1m\n", "MIUIOP(10018): ignore",
                "10018: deny; rejectTime=+1m", "READ_NOTIFICATION_SMS: default",
                "OP_READ_NOTIFICATION_SMS: foreground"};
        for (int mode = 0; mode < entries.length; mode++) {
            check(NotificationSmsAppOps.parseMode(entries[mode]) == mode, entries[mode]);
            check(NotificationSmsAppOps.parseReply(Integer.toString(mode)) == mode, "valid wire mode");
        }
        for (String reply : new String[]{null, "", "00", "5", "-1", "allow", "0\n"})
            check(NotificationSmsAppOps.parseReply(reply) == -1, "invalid wire mode");
        for (String output : new String[]{null, "", "MIUIOP(10019): ignore", "100180: allow",
                "MIUIOP(10018): ask", "READ_SMS: ignore", "10018: ignored", "Permission denied",
                "Uid mode: 10018: ignore", "Uid mode: 10018: deny\n10018: allow",
                "10018: ignore\n10018: deny", "No operations.\nDefault mode: ignore"}) {
            check(NotificationSmsAppOps.parseMode(output) == -1, "unknown, other or ambiguous entry");
            assertNoSet(output, true, -1);
        }
    }

    private static void assertNoSet(String reply, boolean confirmed, int expected) {
        int[] count = {0};
        int mode = NotificationSmsAppOps.mode("com.airsim.phonecontrol", 10001, confirmed, () -> true,
                args -> {
                    check(String.join(" ", args).equals(
                            "/system/bin/cmd appops get --user 0 com.airsim.phonecontrol 10018"), "AVF query only");
                    count[0]++;
                    return reply;
                });
        check(count[0] == 1 && mode == expected, "one read, no write");
    }

    private static void commands() {
        assertNoSet("10018: ignore", false, 1);
        assertNoSet("10018: deny", false, 2);
        assertNoSet("10018: foreground", false, 4);
        assertNoSet("10018: default", true, 3);
        assertNoSet("10018: allow", true, 0);
        String get = "/system/bin/cmd appops get --user 10 " + PACKAGE + " 10018";
        String set = "/system/bin/cmd appops set --user 10 " + PACKAGE + " 10018 allow";
        for (String initial : List.of("ignore", "deny", "foreground")) {
            for (String after : List.of("allow", "deny", "unknown")) {
                List<String> calls = new ArrayList<>();
                int result = NotificationSmsAppOps.mode(PACKAGE, 1_010_001, true, () -> true, args -> {
                    calls.add(String.join(" ", args));
                    if (calls.size() == 2) return "";
                    return "MIUIOP(10018): " + (calls.size() == 1 ? initial : after);
                });
                check(calls.equals(List.of(get, set, get)), "fixed package, profile, operation and readback");
                check(result == ("allow".equals(after) ? 0 : "deny".equals(after) ? 2 : -1), "readback authoritative");
            }
        }
        NotificationSmsAppOps.Command forbidden = args -> { throw new AssertionError("unexpected command"); };
        for (String pkg : List.of("com.other", PACKAGE + ".other", PACKAGE + " 10018"))
            check(NotificationSmsAppOps.mode(pkg, 10001, true, () -> true, forbidden) == -1, "invalid package");
        for (int uid : new int[]{-1, 0, 2000, 100_000, 99_000})
            check(NotificationSmsAppOps.mode(PACKAGE, uid, true, () -> true, forbidden) == -1, "invalid UID");
        check(NotificationSmsAppOps.mode(PACKAGE, 10001, true, () -> false, forbidden) == -1, "denied");
        int[] reads = {0};
        check(NotificationSmsAppOps.mode(PACKAGE, 10001, true, () -> reads[0] == 0, args -> {
            reads[0]++;
            return "10018: ignore";
        }) == -1 && reads[0] == 1, "access revoked before write");
        check(NotificationSmsAppOps.mode(PACKAGE, 10001, true, () -> true, args -> {
            throw new IOException("timeout");
        }) == -1, "timeout");
    }

    private static void binder() throws Exception {
        Process.uid = 0;
        Context app = new Context(PACKAGE);
        Build.MANUFACTURER = "Xiaomi";
        ShizukuBridgeUserService service = new ShizukuBridgeUserService(app);
        Method invoke = service.getClass().getDeclaredMethod("notificationSmsMode", Parcel.class);
        invoke.setAccessible(true);
        Method allowed = service.getClass().getDeclaredMethod("smsAccessAllowed", int.class);
        allowed.setAccessible(true);
        Binder.clears = Binder.restores = 0;
        for (int uid : new int[]{0, 2000, 10002, 110001}) {
            Binder.callingUid = uid;
            check(invoke.invoke(service, new Parcel(1)).equals(-1), "reject foreign caller");
        }
        Binder.callingUid = app.info.uid;
        for (Parcel data : new Parcel[]{new Parcel(), new Parcel(1, 10018), new Parcel(-1), new Parcel(2)})
            check(invoke.invoke(service, data).equals(-1), "exactly one boolean required");
        check(Binder.clears == 0, "rejected before clearing identity");
        for (int confirmed : new int[]{0, 1}) {
            check(invoke.invoke(service, new Parcel(confirmed)).equals(-1), "READ_SMS denied");
            check(Binder.callingUid == app.info.uid, "identity restored");
        }
        check(Binder.clears == 2 && Binder.restores == 2, "balanced identity");
        // Check the gate alone when all conditions are true. Never launch a process.
        app.pm.readSms = 0;
        for (int uid : new int[]{0, 2000, 10001}) {
            Process.uid = uid;
            check(allowed.invoke(service, app.info.uid).equals(uid != 10001), "privileged process only");
        }
        Process.uid = 2000;
        check(allowed.invoke(service, 110001).equals(false), "installed application UID mismatch");
        for (int flags : new int[]{-1, 0, 1, 128}) {
            app.pm.securityCenterFlags = flags;
            check(allowed.invoke(service, app.info.uid).equals(flags > 0), "system security center only");
        }
        Build.MANUFACTURER = "Samsung";
        check(allowed.invoke(service, app.info.uid).equals(false), "other device");
        service.shutdown();
    }

    private static void check(boolean condition, String reason) {
        if (!condition) throw new AssertionError(reason);
        checks++;
    }
}
