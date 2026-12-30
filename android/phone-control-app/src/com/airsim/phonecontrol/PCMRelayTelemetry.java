package com.airsim.phonecontrol;

import java.util.LinkedHashMap;
import java.util.concurrent.atomic.AtomicLong;

/** Samples existing byte counters; no logging, locks or new work on PCM frame threads. */
public final class PCMRelayTelemetry {
    // Counts cover this WebSocket, including the receive-only stage. upBytes
    // counts only valid PCM accepted by the current playback pump.
    record CloudIngress(long received, long invalid, long transitionDrop, boolean receiveOnly,
                        long signalFrames, long dequeuedFrames, long socketFrames) {}
    /** Each counter has one writer. Missing pump evidence is distinct from a measured zero. */
    static final class Playout {
        volatile long signalFrames, dequeuedFrames, socketFrames;
    }
    private record CloudCounters(AtomicLong received, AtomicLong invalid, AtomicLong transitionDrop, boolean receiveOnly) {
        CloudIngress snapshot(Playout playout) {
            return new CloudIngress(received.get(), invalid.get(), transitionDrop.get(), receiveOnly,
                    playout == null ? -1 : playout.signalFrames, playout == null ? -1 : playout.dequeuedFrames,
                    playout == null ? -1 : playout.socketFrames);
        }
    }
    record Sample(long generation, boolean active, long upBytes, long downBytes, String phase, String transport,
                  CloudIngress ingress) {
        Sample(long generation, boolean active, long upBytes, long downBytes, String phase, String transport) {
            this(generation, active, upBytes, downBytes, phase, transport, null);
        }
        Sample(long generation, boolean active, long upBytes, long downBytes, String phase) {
            this(generation,active,upBytes,downBytes,phase,"VoWLAN");
        }
        Sample(long generation, boolean active, long upBytes, long downBytes) {
            this(generation, active, upBytes, downBytes, active ? "ready" : "closed");
        }
    }
    private static final LinkedHashMap<String, Session> sessions = new LinkedHashMap<>();
    private static long next;
    public static final class Session {
        final long generation;
        final AtomicLong up, down;
        final String transport;
        volatile boolean active = true;
        volatile String phase = "connecting";
        private volatile CloudCounters cloud;
        volatile Playout playout;
        Session(long generation, AtomicLong up, AtomicLong down, String transport) {
            this.generation = generation; this.up = up; this.down = down; this.transport = transport;
        }
    }
    static void observeCloud(Session session, AtomicLong received, AtomicLong invalid, AtomicLong transitionDrop,
                             boolean receiveOnly) {
        session.cloud = new CloudCounters(received, invalid, transitionDrop, receiveOnly);
    }
    static synchronized Session begin(String call, AtomicLong up, AtomicLong down) {
        return begin(call,up,down,"VoWLAN");
    }
    public static synchronized Session begin(String call, AtomicLong up, AtomicLong down, String transport) {
        Session session = new Session(++next, up, down, transport);
        bind(call,session);
        return session;
    }
    public static synchronized void bind(String call, Session session) {
        if (call == null || call.isBlank() || session == null) return;
        Session current=sessions.get(call);
        if(current!=null && current.active && current.generation>session.generation)return;
        sessions.remove(call); sessions.put(call, session);
        while (sessions.size() > 8) sessions.remove(sessions.keySet().iterator().next());
    }
    public static void ready(Session session) { if (session != null) session.phase = "ready"; }
    public static void failed(Session session) { if (session != null) session.phase = "failed"; }
    public static void end(Session session) {
        if (session != null) { session.active = false; if (!session.phase.equals("failed")) session.phase = "closed"; }
    }
    static synchronized Sample sample(String call) {
        Session session = sessions.get(call);
        if (session == null) return null;
        String phase = session.phase;
        CloudCounters cloud = session.cloud;
        return new Sample(session.generation, session.active, session.up.get(), session.down.get(), phase,
                session.transport, cloud == null ? null : cloud.snapshot(session.playout));
    }
}
