package com.airsim.phonecontrol;
import android.os.Handler;
import android.telecom.Call;
import java.lang.reflect.*;
import java.util.Map;

/** Real production timer/repository, synthetic Telecom calls, explicit timer firing and queued main thread. */
public final class RemoteCallHangupGuardTests {
    static int checks;
    static void check(boolean ok, String message) { checks++; if (!ok) throw new AssertionError(message); }
    static Object ticket(String id) throws Exception {
        var field = RemoteCallHangupGuard.class.getDeclaredField("pending"); field.setAccessible(true);
        return ((Map<?,?>)field.get(null)).get(id);
    }
    static void expire(String id, Object ticket) throws Exception {
        for (Method m : RemoteCallHangupGuard.class.getDeclaredMethods()) if (m.getName().equals("expire")) {
            m.setAccessible(true);
            if (m.getParameterCount() == 1) m.invoke(null, id); else m.invoke(null, id, ticket);
            return;
        }
        throw new AssertionError("timer expiry method missing");
    }
    static void scopedRecoveryCancelsOriginalTimer() throws Exception {
        var call = new Call(Call.STATE_ACTIVE);
        String id = CallRepository.add(call);
        var first = DirectCallOwnership.beginScoped("recovery-test", id);
        try {
            DirectCallOwnership.pcmReady(first);
            DirectCallOwnership.pcmClosed(first, false);
            Object originalTimer = ticket(id);
            check(originalTimer != null, "lost scoped PCM must retain bounded orphan cleanup");
            var futureField = originalTimer.getClass().getDeclaredField("future"); futureField.setAccessible(true);
            var future = (java.util.concurrent.ScheduledFuture<?>)futureField.get(originalTimer);
            check(future.getDelay(java.util.concurrent.TimeUnit.SECONDS) >= 40, "scoped grace must cover iOS 30 s recovery");
            expire(id, originalTimer); // Already queued when the new PCM arrives.
            var resumed = DirectCallOwnership.beginScoped("recovery-test", id);
            DirectCallOwnership.pcmReady(resumed);
            Handler.drain();
            check(ticket(id) == null, "valid reconnect cancels original hangup ticket");
            check(RemoteCallAudioScope.SHARED.ownsCall(id), "new socket rebinds the original native call");
            check(call.getState() == Call.STATE_ACTIVE, "queued old expiry cannot end recovered call");
            DirectCallOwnership.pcmClosed(resumed, true); // TLS proxy gets the same v2 grace.
            check(call.getState() == Call.STATE_ACTIVE, "v2 proxy disconnect must not hang up immediately");
            expire(id, ticket(id)); Handler.drain();
            check(call.getState() == Call.STATE_DISCONNECTED, "unrecovered scoped call still expires");
            try { DirectCallOwnership.beginScoped("recovery-test", id); throw new AssertionError("dead call rebound"); }
            catch (SecurityException expected) { checks++; }
        } finally { RemoteCallHangupGuard.ownerBound(id); CallRepository.remove(call); }
    }
    public static void main(String[] args) throws Exception {
        scopedRecoveryCancelsOriginalTimer();
        var call = new Call(Call.STATE_ACTIVE);
        var other = new Call(Call.STATE_ACTIVE);
        String id = CallRepository.add(call), otherID = CallRepository.add(other);
        Object owner = new Object();
        try {
            RemoteCallHangupGuard.ownerLost(id);
            expire(id, ticket(id)); // Timer has already queued its work on the UI thread.
            RemoteCallAudioScope.SHARED.bind(owner, id);
            RemoteCallHangupGuard.ownerBound(id);
            Handler.drain();
            check(call.getState() == Call.STATE_ACTIVE, "reconnect before UI execution must cancel queued hangup");
            RemoteCallAudioScope.SHARED.release(owner);

            RemoteCallHangupGuard.ownerLost(id);
            Object old = ticket(id);
            RemoteCallHangupGuard.ownerLost(id);
            Object current = ticket(id);
            expire(id, old); Handler.drain();
            check(call.getState() == Call.STATE_ACTIVE, "stale timer must not hang up a newer generation");
            check(ticket(id) == current, "stale timer must not remove newer pending timer");

            RemoteCallAudioScope.SHARED.bind(owner, id);
            expire(id, current); Handler.drain();
            check(call.getState() == Call.STATE_ACTIVE, "temporary recovery owner protects live call at expiry");
            RemoteCallAudioScope.SHARED.release(owner);
            RemoteCallHangupGuard.ownerLost(id);
            expire(id, ticket(id)); Handler.drain();
            check(call.getState() == Call.STATE_DISCONNECTED, "truly lost owner still hangs up");
            check(other.getState() == Call.STATE_ACTIVE, "hangup remains scoped to exact call");

            RemoteCallHangupGuard.ownerLost(otherID);
            expire(otherID, ticket(otherID));
            other.setStateForTest(Call.STATE_DISCONNECTED);
            Handler.drain();
            check(other.getState() == Call.STATE_DISCONNECTED, "terminal call cannot be resurrected");
        } finally {
            RemoteCallAudioScope.SHARED.release(owner);
            RemoteCallHangupGuard.ownerBound(id); RemoteCallHangupGuard.ownerBound(otherID);
            Handler.drain(); CallRepository.remove(call); CallRepository.remove(other);
        }
        System.out.println("RemoteCallHangupGuardTests passed: " + checks + " checks; production guard and repository, no real calls");
    }
}
