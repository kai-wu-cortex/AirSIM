package com.airsim.phonecontrol;

import android.Manifest;
import android.app.AppOpsManager;
import android.app.role.RoleManager;
import android.content.ComponentName;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.telecom.TelecomManager;

import java.io.File;
import java.io.IOException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.Consumer;

/** Standalone only. A preference, a Telecom grant and a delivered Call are distinct facts. */
public final class BackgroundCalls {
    private static final String MODE = "background";
    private static final String QUIET_OUTPUT = "background_output_v1";
    private static final String SLEEP = "background_sleep_v1";
    private static final String PREVIOUS = "previous_app_op";
    private static final AtomicBoolean changing = new AtomicBoolean();
    private static volatile boolean observed;

    private BackgroundCalls() {}

    private static SharedPreferences preferences(Context context) {
        return context.getSharedPreferences("call_mode", Context.MODE_PRIVATE);
    }

    public static boolean enabled(Context context) {
        return preferences(context).getBoolean(MODE, false) && RuntimeMode.isStandalone(context);
    }

    static boolean needsChoice(Context context) {
        return Build.VERSION.SDK_INT >= 31 && RuntimeMode.isStandalone(context)
                && !preferences(context).contains(MODE) && !defaultDialer(context);
    }

    static void chooseStandard(Context context) {
        preferences(context).edit().putBoolean(MODE, false).remove(QUIET_OUTPUT).remove(SLEEP).apply();
    }

    static boolean quietOutput(Context context) {
        return preferences(context).getBoolean(QUIET_OUTPUT, false) && enabled(context);
    }

    static boolean sleep(Context context) {
        return preferences(context).getBoolean(SLEEP, false) && enabled(context);
    }

    static void setQuietOutput(Context context, boolean on) {
        preferences(context).edit().putBoolean(QUIET_OUTPUT, on && enabled(context)).apply();
    }

    static void setSleep(Context context, boolean on) {
        preferences(context).edit().putBoolean(SLEEP, on && enabled(context)).apply();
    }

    static boolean defaultDialer(Context context) {
        RoleManager roles = context.getSystemService(RoleManager.class);
        return roles != null && roles.isRoleHeld(RoleManager.ROLE_DIALER);
    }

    private static ComponentName component(Context context) {
        return new ComponentName(context.getPackageName(), BackgroundInCallService.class.getName());
    }

    private static boolean granted(Context context) {
        if (Build.VERSION.SDK_INT < 31) return false;
        try {
            TelecomManager telecom = context.getSystemService(TelecomManager.class);
            return telecom != null && telecom.hasManageOngoingCallsPermission();
        } catch (RuntimeException denied) {
            return false;
        }
    }

    public static boolean available(Context context) {
        return defaultDialer(context) || (enabled(context) && granted(context)
                && context.getPackageManager().getComponentEnabledSetting(component(context))
                == PackageManager.COMPONENT_ENABLED_STATE_ENABLED);
    }

    public static boolean canExecute(Context context, String action) {
        if ("send_sms".equals(action)) return true;
        if (!available(context)) return false;
        // Allow hangup/reject even when the PCM bridge drops mid-call.
        return !enabled(context) || !("dial".equals(action) || "answer".equals(action))
                || ShizukuBridgeManager.get(context).bridgeRunning();
    }

    static void receivedCall() { observed = true; }

    static String status(Context context) {
        if (changing.get()) return "正在更新后台通话授权…";
        if (!enabled(context)) return preferences(context).contains(PREVIOUS)
                ? "标准模式 · 上次授权尚未恢复，请重试清理" : "标准模式";
        if (defaultDialer(context)) return "请在系统默认应用中将电话切回原拨号器";
        if (!available(context)) return "后台通话未授权，请检查 Root 后重试。短信仍可独立收发。";
        return observed ? "本次运行已收到后台通话回调" : "已授权，等待首次通话回调";
    }

    static boolean pendingRestore(Context context) {
        return preferences(context).contains(PREVIOUS) && !enabled(context);
    }

    /** Only explicit settings actions can change AppOps. Never silently re-grant on boot. */
    static void change(Context context, boolean enable, Consumer<String> done) {
        change(context, enable, BackgroundCalls::setOp, done);
    }

    interface OpWriter {
        void set(int uid, String name, String op, int mode) throws Exception;
    }

    static void change(Context context, boolean enable, OpWriter writer, Consumer<String> done) {
        Context app = context.getApplicationContext();
        if (!RuntimeMode.isStandalone(app) || Build.VERSION.SDK_INT < 31) {
            done.accept("Root 后台通话需要 Android 12 或更高版本的 Standalone");
            return;
        }
        TelecomManager telecom = app.getSystemService(TelecomManager.class);
        try {
            if (!CallRepository.callIDs().isEmpty() || (telecom != null && telecom.isInCall())) {
                done.accept("请在通话结束后切换模式");
                return;
            }
        } catch (SecurityException denied) {
            done.accept("请先允许电话状态权限，再切换模式");
            return;
        }
        if (!changing.compareAndSet(false, true)) {
            done.accept("正在更新通话模式");
            return;
        }
        // Block all role automation immediately, even if su is denied or the process dies.
        if (enable) preferences(app).edit().putBoolean(MODE, true).apply();
        observed = false;
        new Thread(() -> {
            try {
                configure(app, enable, writer);
            } catch (Exception error) {
                BridgeLog.info("background_calls_setup_failed type=" + error.getClass().getSimpleName());
            } finally {
                changing.set(false);
                new Handler(Looper.getMainLooper()).post(() -> done.accept(status(app)));
            }
        }, "airsim-call-mode").start();
    }

    private static void configure(Context app, boolean enable, OpWriter writer) throws Exception {
        SharedPreferences prefs = preferences(app);
        PackageManager packages = app.getPackageManager();
        ComponentName service = component(app);
        if (!enable) {
            packages.setComponentEnabledSetting(service, PackageManager.COMPONENT_ENABLED_STATE_DEFAULT,
                    PackageManager.DONT_KILL_APP);
            chooseStandard(app);
            if (!prefs.contains(PREVIOUS)) return;
        }
        String op = AppOpsManager.permissionToOp(Manifest.permission.MANAGE_ONGOING_CALLS);
        if (op == null) throw new IOException("unsupported AppOp");
        AppOpsManager ops = app.getSystemService(AppOpsManager.class);
        int uid = android.os.Process.myUid();
        String name = app.getPackageName();
        int current = ops.unsafeCheckOpRawNoThrow(op, uid, name);
        if (enable) {
            if (!granted(app) && current != AppOpsManager.MODE_ALLOWED) {
                // Persist before granting so even an interrupted setup can be undone.
                if (!prefs.edit().putInt(PREVIOUS, current).commit()) throw new IOException("save AppOp");
                writer.set(uid, name, op, AppOpsManager.MODE_ALLOWED);
            }
            if (!granted(app)) throw new IOException("Telecom denied call management");
            packages.setComponentEnabledSetting(service, PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
                    PackageManager.DONT_KILL_APP);
        } else {
            // Leave grants that predate our opt-in and subsequent external changes alone.
            if (current == AppOpsManager.MODE_ALLOWED) {
                int previous = prefs.getInt(PREVIOUS, AppOpsManager.MODE_DEFAULT);
                writer.set(uid, name, op, previous);
                if (ops.unsafeCheckOpRawNoThrow(op, uid, name) != previous)
                    throw new IOException("restore AppOp");
            }
            prefs.edit().remove(PREVIOUS).apply();
        }
    }

    private static void setOp(int uid, String name, String op, int mode) throws Exception {
        String command = TelecomRolePolicy.appOpCommand(uid / 100_000, name, op, mode);
        String su = new File("/system/bin/su").canExecute() ? "/system/bin/su" : "su";
        Process process = new ProcessBuilder(su, "-c", command).redirectErrorStream(true)
                .redirectOutput(new File("/dev/null")).start();
        try {
            if (!process.waitFor(20, TimeUnit.SECONDS) || process.exitValue() != 0)
                throw new IOException("Root AppOp request failed");
        } finally {
            if (process.isAlive()) process.destroyForcibly();
        }
    }
}
