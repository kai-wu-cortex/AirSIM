package com.airsim.phonecontrol;

import java.util.LinkedHashMap;
import java.util.concurrent.atomic.AtomicLong;

/** Samples existing byte counters; no logging, locks or new work on PCM frame threads. */
public final class PCMRelayTelemetry {
    record Sample(long generation, boolean active, long upBytes, long downBytes, String phase, String transport) {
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
        Session(long generation, AtomicLong up, AtomicLong down, String transport) {
            this.generation = generation; this.up = up; this.down = down; this.transport = transport;
        }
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
        return session == null ? null : new Sample(session.generation, session.active, session.up.get(), session.down.get(), session.phase, session.transport);
    }
}
