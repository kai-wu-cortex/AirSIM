package com.airsim.phonecontrol;

import android.content.Context;
import android.os.PowerManager;

/** Only short network work and the lifetime of a real cloud call need CPU time. */
final class RelayPower {
    private RelayPower() {}

    static RelayPowerLease call(Context context) { return lease(context, "AirSIM:CloudCall", 90_000); }
    static RelayPowerLease sync(Context context) { return lease(context, "AirSIM:RelaySync", 20_000); }

    private static RelayPowerLease lease(Context context, String tag, long duration) {
        try {
            PowerManager manager = context.getSystemService(PowerManager.class);
            if (manager != null) {
                PowerManager.WakeLock lock = manager.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, tag);
                lock.setReferenceCounted(false);
                return new RelayPowerLease(lock::acquire, () -> {
                    if (lock.isHeld()) lock.release();
                }, duration);
            }
        } catch (RuntimeException unavailable) {
            BridgeLog.info("relay_cpu_guard_unavailable");
        }
        return new RelayPowerLease(ms -> {}, () -> {}, duration);
    }
}
