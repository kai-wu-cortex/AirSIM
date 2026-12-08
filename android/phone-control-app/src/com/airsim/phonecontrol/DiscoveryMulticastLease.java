package com.airsim.phonecontrol;

import android.content.Context;
import android.net.wifi.WifiManager;

/** Receive mDNS queries while interface-bound discovery is active. */
final class DiscoveryMulticastLease implements AutoCloseable {
    private WifiManager.MulticastLock lock;
    private long retryAt;

    synchronized void acquire(Context context) {
        if (lock != null && lock.isHeld()) return;
        long now = android.os.SystemClock.elapsedRealtime();
        if (now < retryAt) return;
        retryAt = now + 30_000;
        WifiManager.MulticastLock pending = null;
        try {
            WifiManager wifi = context.getApplicationContext().getSystemService(WifiManager.class);
            if (wifi == null) return;
            pending = wifi.createMulticastLock("AirSIM-local-discovery");
            pending.setReferenceCounted(false);
            pending.acquire();
            lock = pending;
            retryAt = 0;
            BridgeLog.info("vowlan_multicast_acquired");
        } catch (RuntimeException error) {
            if (pending != null) {
                try { if (pending.isHeld()) pending.release(); } catch (RuntimeException ignored) {}
            }
            BridgeLog.error("vowlan_multicast_acquire_failed", error);
        }
    }

    @Override public synchronized void close() {
        WifiManager.MulticastLock old = lock;
        lock = null;
        retryAt = 0;
        if (old != null) {
            try { if (old.isHeld()) old.release(); }
            catch (RuntimeException error) { BridgeLog.error("vowlan_multicast_release_failed", error); }
        }
    }
}
