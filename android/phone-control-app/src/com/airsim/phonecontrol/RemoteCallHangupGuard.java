package com.airsim.phonecontrol;

import android.os.Handler;
import android.os.Looper;

import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;

/**
 * If the iPhone that owns an answered call is force-quit or loses its media/control
 * socket, Android must still be able to end the carrier call. A short grace period
 * allows a normal reconnect; after it expires, disconnect only that exact call.
 */
final class RemoteCallHangupGuard {
    private static final long GRACE_SECONDS = 12;
    private static final ScheduledExecutorService scheduler =
            Executors.newSingleThreadScheduledExecutor(r -> {
                Thread thread = new Thread(r, "airsim-remote-call-hangup");
                thread.setDaemon(true);
                return thread;
            });
    private static final Map<String, Pending> pending = new HashMap<>();

    private RemoteCallHangupGuard() {}

    private static final class Pending {
        ScheduledFuture<?> future;
        void cancel() { if (future != null) future.cancel(false); }
    }

    static synchronized void ownerBound(String callID) {
        if (callID == null || callID.isEmpty()) return;
        Pending previous = pending.remove(callID);
        if (previous != null) previous.cancel();
    }

    static synchronized void ownerLost(String callID) {
        ownerLost(callID, GRACE_SECONDS);
    }

    /** Bounded grace for v2 call-bound PCM; legacy transports retain their 12 s policy. */
    static synchronized void ownerLost(String callID, long graceSeconds) {
        if (callID == null || callID.isEmpty()) return;
        Pending previous = pending.remove(callID);
        if (previous != null) previous.cancel();
        Pending ticket = new Pending();
        pending.put(callID, ticket);
        ticket.future = scheduler.schedule(() -> expire(callID, ticket), Math.min(45, Math.max(GRACE_SECONDS, graceSeconds)), TimeUnit.SECONDS);
    }

    private static void expire(String callID, Pending ticket) {
        // Cancellation must invalidate work already queued on the main thread, too.
        new Handler(Looper.getMainLooper()).post(() -> {
            synchronized (RemoteCallHangupGuard.class) {
                if (pending.get(callID) != ticket) return;
                pending.remove(callID);
                // Use the scope directly: the registry calls us while holding its own lock.
                synchronized (RemoteCallAudioScope.SHARED) {
                    if (RemoteCallAudioScope.SHARED.ownsCall(callID)) return;
                    int state = CallRepository.state(callID);
                    if (state == android.telecom.Call.STATE_ACTIVE
                            || state == android.telecom.Call.STATE_RINGING
                            || state == android.telecom.Call.STATE_DIALING
                            || state == android.telecom.Call.STATE_HOLDING) {
                        BridgeLog.info("remote_owner_lost_hangup");
                        // Do not enqueue again after the final generation/ownership check.
                        CallRepository.disconnectOnMainThread(callID);
                    }
                }
            }
        });
    }
}
