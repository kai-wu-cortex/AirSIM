package com.airsim.phonecontrol;

import android.app.KeyguardManager;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;
import android.os.SystemClock;
import android.telecom.Call;

/** Screen events can precede binding the non-UI InCallService. Keep no call or Activity references. */
final class RemoteScreen {
    private static final RemoteScreenPolicy policy = new RemoteScreenPolicy();
    private static BroadcastReceiver monitor;

    /** Called on the main thread on startup and after preference changes. */
    static void refresh(Context app) {
        if (Build.VERSION.SDK_INT < 31) return;
        if (!BackgroundCalls.sleep(app)) {
            policy.unlocked();
            if (monitor != null) {
                app.unregisterReceiver(monitor);
                monitor = null;
            }
            return;
        }
        if (monitor != null) return;
        BroadcastReceiver receiver = new BroadcastReceiver() {
            @Override public void onReceive(Context context, Intent intent) {
                switch (intent.getAction()) {
                    case Intent.ACTION_SCREEN_OFF -> policy.screenOff();
                    case Intent.ACTION_SCREEN_ON -> policy.screenOn(SystemClock.elapsedRealtime());
                    case Intent.ACTION_USER_PRESENT -> policy.unlocked();
                }
            }
        };
        IntentFilter filter = new IntentFilter(Intent.ACTION_SCREEN_OFF);
        filter.addAction(Intent.ACTION_SCREEN_ON);
        filter.addAction(Intent.ACTION_USER_PRESENT);
        try {
            if (Build.VERSION.SDK_INT >= 33)
                app.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED);
            else app.registerReceiver(receiver, filter);
            monitor = receiver;
            if (!app.getSystemService(PowerManager.class).isInteractive()) policy.screenOff();
        } catch (RuntimeException unavailable) {
            BridgeLog.info("remote_screen_monitor_unavailable");
        }
    }

    static void added(Context context, String id) {
        policy.cancel();
        if (monitor == null || !BackgroundCalls.sleep(context) || CallRepository.callIDs().size() != 1) return;
        PowerManager power = context.getSystemService(PowerManager.class);
        KeyguardManager guard = context.getSystemService(KeyguardManager.class);
        if (power != null && guard != null)
            policy.added(id, power.isInteractive(), guard.isKeyguardLocked(), SystemClock.elapsedRealtime());
    }

    static void update(Context context, Call sole, boolean owned) {
        if (sole == null) {
            policy.cancel();
            return;
        }
        String id = CallRepository.id(sole);
        if (!policy.request(id, owned && eligible(sole.getState()), SystemClock.elapsedRealtime())) return;
        Context app = context.getApplicationContext();
        new Handler(Looper.getMainLooper()).postDelayed(() -> {
            if (valid(app, id)) ShizukuBridgeManager.get(app).sleepForRemoteCall(id);
        }, 450);
    }

    private static boolean eligible(int state) {
        return state == Call.STATE_ACTIVE || state == Call.STATE_DIALING;
    }

    static boolean valid(Context app, String id) {
        if (!policy.valid(id, SystemClock.elapsedRealtime()) || !BackgroundCalls.sleep(app)
                || BackgroundCalls.defaultDialer(app) || !eligible(CallRepository.state(id))
                || CallRepository.callIDs().size() != 1
                || !RemoteAudioSessionRegistry.ownsCall(java.util.List.of(id))) return false;
        PowerManager power = app.getSystemService(PowerManager.class);
        KeyguardManager guard = app.getSystemService(KeyguardManager.class);
        return power != null && power.isInteractive() && guard != null && guard.isKeyguardLocked();
    }
}
