package com.airsim.phonecontrol;

import java.util.HashMap;
import java.util.Map;

/** Binds one authenticated PCM lease to a specific Telecom call, never "any current call". */
public final class DirectCallOwnership {
    public static final class Lease {
        private final String host;
        private String callID = "";
        private boolean pcmAttached;
        private PCMRelayTelemetry.Session telemetry;
        private boolean pcmReady;
        private boolean closed;
        private boolean callScoped;
        private Lease(String host) { this.host = host; }
    }
    private static final Map<String, Lease> sessions = new HashMap<>();
    private DirectCallOwnership() {}

    public static synchronized Lease begin(String host) {
        Lease lease = capture(host);
        lease.pcmAttached = true;
        return lease;
    }
    public static synchronized Lease beginScoped(String host, String callID) {
        if (!CallRepository.permitsPCM(callID)) throw new SecurityException("original call not active");
        Lease lease = capture(host);
        if (!lease.callID.isEmpty() && !lease.callID.equals(callID))
            throw new SecurityException("PCM owner changed");
        lease.callID = callID;
        lease.callScoped = true;
        lease.pcmAttached = true;
        return lease;
    }
    public static synchronized Lease capture(String host) {
        Lease previous = sessions.get(host);
        if (previous != null && previous.callScoped && !previous.callID.isEmpty()) {
            int state = CallRepository.state(previous.callID);
            if (state < 0 || state == android.telecom.Call.STATE_DISCONNECTED
                    || state == android.telecom.Call.STATE_DISCONNECTING) {
                // A failed first attachment has no PCM owner to release in pcmClosed.
                // Retire only its dead instance so the next call can use this endpoint.
                previous.closed = true;
                RemoteCallAudioScope.SHARED.release(previous);
                RemoteCallHangupGuard.ownerBound(previous.callID);
                sessions.remove(host);
            }
        }
        return sessions.computeIfAbsent(host, Lease::new);
    }
    public static void record(String host, String callID) { record(host, callID, capture(host)); }
    public static void record(String host, String callID, Lease expected) {
        if (callID == null || callID.isEmpty()) return;
        boolean abandoned;
        synchronized (DirectCallOwnership.class) {
            abandoned = expected == null || expected.closed || sessions.get(host) != expected;
            if (!abandoned && expected.callID.isEmpty()) expected.callID = callID;
            if (!abandoned && expected.pcmReady) {
                RemoteCallAudioScope.SHARED.bind(expected, expected.callID);
                PCMRelayTelemetry.bind(expected.callID, expected.telemetry);
            }
        }
        if (abandoned) CallRepository.disconnect(callID);
    }
    public static void disconnectHost(String host) { end(existing(host), true); }
    public static void pcmReady(Lease lease) { pcmReady(lease, null); }
    static synchronized void pcmReady(Lease lease, PCMRelayTelemetry.Session telemetry) {
        if (lease == null || lease.closed || sessions.get(lease.host) != lease) return;
        lease.pcmReady = true;
        lease.telemetry = telemetry;
        PCMRelayTelemetry.bind(lease.callID, telemetry);
        RemoteCallAudioScope.SHARED.bind(lease, lease.callID);
        RemoteCallHangupGuard.ownerBound(lease.callID);
    }
    /** A failed first handshake has no established media owner to lose. Keep
     * the control lease so a retry/late dial receipt binds the same carrier call. */
    public static void pcmClosed(Lease lease, boolean disconnect) {
        synchronized (DirectCallOwnership.class) {
            if (lease == null || lease.closed || sessions.get(lease.host) != lease) return;
            lease.pcmAttached = false;
            if (!lease.pcmReady) return;
        }
        end(lease, disconnect);
    }

    private static synchronized Lease existing(String host) { return sessions.get(host); }
    public static void end(Lease lease, boolean disconnect) {
        if (lease == null) return;
        String id;
        synchronized (DirectCallOwnership.class) {
            if (lease.closed) return;
            lease.closed = true;
            RemoteCallAudioScope.SHARED.release(lease);
            if (sessions.get(lease.host) == lease) sessions.remove(lease.host);
            id = lease.callID;
        }
        if (disconnect && !lease.callScoped && !id.isEmpty()) CallRepository.disconnect(id);
        else if (!id.isEmpty()) {
            if (lease.callScoped) RemoteCallHangupGuard.ownerLost(id, 45);
            else RemoteCallHangupGuard.ownerLost(id);
        }
    }
}
