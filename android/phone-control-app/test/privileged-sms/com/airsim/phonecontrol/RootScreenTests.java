package com.airsim.phonecontrol;

/** Real privileged handler, simulated display, keyguard, UID and clock. */
public final class RootScreenTests {
    public static void main(String[] args) throws Exception {
        var service = new ShizukuBridgeUserService();
        var context = new android.content.Context("fixture");
        var field = ShizukuBridgeUserService.class.getDeclaredField("serviceContext");
        field.setAccessible(true);
        field.set(service, context);
        var standalone = ShizukuBridgeUserService.class.getDeclaredField("standalonePCM");
        standalone.setAccessible(true);
        context.power.interactive = context.guard.locked = true;
        android.os.Process.uid = 0;
        check("unavailable".equals(service.sleepLockedScreen(9900)), "AVF excluded");
        standalone.set(service, true);
        android.os.Process.uid = 2000;
        check("unavailable".equals(service.sleepLockedScreen(9900)), "shell excluded");
        android.os.Process.uid = 0;
        context.guard.locked = false;
        check("skipped".equals(service.sleepLockedScreen(9900)), "unlock while queued");
        context.guard.locked = true;
        context.power.interactive = false;
        check("skipped".equals(service.sleepLockedScreen(9900)), "already asleep");
        context.power.interactive = true;
        for (long t : new long[]{0, 9499, 10001})
            check("expired".equals(service.sleepLockedScreen(t)), "bad timestamp");
        check(context.power.sleepAt == 0, "no early sleep");
        check("requested".equals(service.sleepLockedScreen(9900))
                && context.power.sleepAt == 9900, "forward original time to power service");
        context.power.beforeSleep = () -> { throw new SecurityException(); };
        check("requested via=cmd api_error=SecurityException".equals(
                service.sleepLockedScreen(9900, () -> "requested via=cmd")), "failed sleep API");
        context.power.beforeSleep = () -> {
            context.guard.locked = false;
            throw new SecurityException();
        };
        check("skipped".equals(service.sleepLockedScreen(9900, () -> {
            throw new AssertionError("must not run command after unlock");
        })), "check lock again before command");
        System.out.println("RootScreenTests passed: root, keyguard, expiry and sleep fallback");
    }
    private static void check(boolean ok, String message) {
        if (!ok) throw new AssertionError(message);
    }
}
