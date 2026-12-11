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
    public static void main(String[] args) throws Exception {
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
