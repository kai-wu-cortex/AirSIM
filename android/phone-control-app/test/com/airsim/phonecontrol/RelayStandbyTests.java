package com.airsim.phonecontrol;

import java.io.IOException;
import java.util.concurrent.atomic.AtomicInteger;

import static com.airsim.phonecontrol.RelayCommandRetryState.Link.*;
import static com.airsim.phonecontrol.RelayCommandRetryState.health;

/** Monotonic times replay screen-off, handoffs, stale callbacks and throttling. */
public final class RelayStandbyTests {
    static void check(boolean ok, String reason) { if (!ok) throw new AssertionError(reason); }
    public static void main(String[] args) throws Exception {
        var h = new RelayHeartbeatSchedule();
        h.succeeded(1, 0);
        h.screenOff(true);
        check(!h.due(1, 10_000) && h.due(1, 75_000), "screen off must leave a retry window");
        h.succeeded(1, 75_000);
        h.screenOff(false);
        check(!h.due(1, 150_000), "foreground should avoid excess requests");
        h.recover(1, 151_000);
        check(h.due(1, 151_000), "validated network must prompt a heartbeat");
        h.succeeded(1, 151_100);
        h.recover(1, 151_200);
        check(!h.due(1, 151_200), "coalesce network and screen callbacks");
        h.failed(1, 272_000, 360_000);
        h.screenOff(true);
        h.recover(1, 300_000);
        check(!h.due(1, 631_999) && h.due(1, 632_000), "respect Retry-After even on recovery");
        check(h.due(2, 320_000), "QR replacement bypasses previous server cooldown");
        h.succeeded(2, 320_000);
        h.recover(1, 330_000);
        check(!h.due(2, 330_000), "old recovery must not wake another device");
        h.failed(2, 390_000, 30_000, false);
        h.recover(2, 391_000);
        check(h.due(2, 391_000), "transport failures can recover before their backoff expires");
        h.succeeded(2, 391_500);
        for (int gap : new int[]{332_000, 338_000}) {
            long now = 391_500L + gap;
            check(h.due(2, now), "long sleep must recover right away");
            h.succeeded(2, now);
            check(!h.due(2, now), "do not replay missed beats");
            h = new RelayHeartbeatSchedule(); h.succeeded(2, 391_500);
        }

        // Xiaomi foreground trace: a 120 s tick plus 12 s of I/O and a full
        // 30 s cooldown exceeded the 150 s online window on consecutive requests.
        var late = new RelayHeartbeatSchedule();
        late.succeeded(4, 0);
        late.failed(4, 132_368, new IOException("timeout"), true);
        check(!late.due(4, 132_368) && late.due(4, 135_000), "one bounded retry before heartbeat expiry");
        late.recover(4, 135_100);
        late.failed(4, 136_000, new IOException("offline"), true);
        check(!late.due(4, 165_999) && late.due(4, 166_000), "keep backoff on repeated I/O errors");
        late.succeeded(4, 167_000);
        late.failed(4, 290_000, new RelayHTTPException(429, "", 180_000), true);
        late.failed(4, 291_000, new IOException("manual request offline"), true);
        late.recover(4, 292_000);
        check(!late.due(4, 469_999) && late.due(4, 470_000), "an HTTP cooldown still wins");
        late.succeeded(4, 471_000);
        late.failed(4, 594_000, new IOException("timeout"), true);
        check(late.due(4, 597_000), "a real receipt restores the retry budget");
        late.succeeded(5, 600_000);
        late.failed(5, 732_000, new IOException("timeout"), false);
        check(late.deadline(5) == 762_000, "do not change shared Relay policy");
        late.succeeded(6, 800_000);
        late.screenOff(true);
        late.failed(6, 872_000, new IOException("timeout"), true);
        check(late.deadline(6) == 902_000, "normal 60 s standby does not need an early retry");

        late.succeeded(7, 950_000);
        late.failed(6, 1_080_000, new IOException("old host"), true);
        late.failed(7, 1_081_000, new RelayHTTPException(503, ""), true);
        check(late.deadline(7) == 1_111_000, "HTTP errors without Retry-After still back off");
        late.failed(8, 1_120_000, new IOException("new host"), true);
        check(late.deadline(8) == 1_150_000, "no rapid retries before the first successful receipt");

        var probe = new RelayHeartbeatSchedule();
        probe.succeeded(7, 0);
        probe.probe(7, 59_000);
        check(!probe.due(7, 59_000), "ignore a late standby probe after resuming");
        probe.screenOff(true);
        probe.probe(7, 1_000);
        check(!probe.due(7, 1_000), "repeated probes must not flood the network");
        probe.probe(7, 57_000);
        check(probe.due(7, 57_000), "probe arriving just before local deadline still causes a real receipt");
        probe.failed(7, 57_000, 300_000);
        probe.probe(7, 130_000);
        check(!probe.due(7, 130_000), "a server probe cannot bypass cooldown");
        var history = new RelayHeartbeatSchedule();
        history.succeeded(1, 20_000);
        history.screenOff(true);
        history.screenOff(false);
        history.succeeded(1, 389_000);
        check(history.lastStandbyGap(1) == 369_000, "a successful wake must not erase the preceding screen-off gap");
        history.succeeded(1, 392_000);
        check(history.lastStandbyGap(1) == 369_000, "a subsequent on-screen refresh does not erase evidence");
        history.screenOff(true);
        history.succeeded(1, 452_000);
        check(history.lastStandbyGap(1) == 60_000, "healthy standby sample replaces a stale gap");
        history.succeeded(2, 480_000);
        check(history.lastStandbyGap(2) < 0 && history.lastStandbyGap(1) < 0, "do not borrow another pairing's gap");
        var state = new RelayNetworkState<String>();
        check(!state.available("wifi"), "initial network should not race start");
        check(!state.validated("wifi", true) && !state.available("wifi"), "no initial or duplicate reset");
        check(state.available("cell"), "direct handoff");
        check(!state.lost("wifi") && !state.blocked("wifi", false), "ignore stale old path");
        check(state.lost("cell") && !state.lost("cell"), "loss exactly once");
        check(state.available("wifi"), "reconnect after loss");
        check(!state.blocked("wifi", false), "initial unblocked");
        check(!state.blocked("wifi", true) && state.blocked("wifi", false), "unblock edges");
        check(!state.validated("wifi", true) && !state.validated("wifi", false)
                && state.validated("wifi", true), "regained validation");
        check(!state.validated("wifi", true), "validation must not restart a healthy connection");

        var r = new RelayCommandRetryState();
        long e = r.configure("first");
        long old = r.networkVersion();
        AtomicInteger closed = new AtomicInteger();
        check(r.attach(e, old, closed::incrementAndGet), "socket should attach");
        r.failedFor(e, 10L, 0, new IOException(), 0);
        r.networkChanged(e, 11L);
        check(closed.get() == 1 && r.remainingMillis(11L) == 0, "cancel stale socket and clear network cooldown");
        check(!r.attach(e, old, closed::incrementAndGet) && closed.get() == 2, "late socket must be closed");
        check(r.failedFor(e, old, 12L, 0L, new IOException(), 0) == null, "ignore stale socket error");
        r.failedFor(e, 20L, 0, new RelayHTTPException(429,"overload",75_000),0);
        r.networkChanged(e, 21L);
        check(r.remainingMillis(21L) >= 74_999, "handoff must not bypass overload cooldown");
        long next = r.configure("second");
        long version = r.networkVersion();
        check(r.attach(next, version, closed::incrementAndGet), "new phone");
        r.networkChanged(e,30L);
        check(closed.get()==2, "stale event closed new registration");

        // Xiaomi in Doze resumed its local timer after 52.5 s and 52.9 s.
        // Let the negotiated minute probe arrive before rotating its socket.
        var isolated = new RelayCommandRetryState();
        long current = isolated.configure("test");
        for (long when : new long[]{52_544, 52_939, 60_000, 67_000}) {
            check(!isolated.shouldRecover(current, when, health(true, when, 0, true), false, false),
                    "screen-off connection dropped before scheduled probe: " + when);
        }
        check(isolated.shouldRecover(current, 75_001, health(true, 75_001, 0, true), false, false),
                "silent command sockets must still recover within the heartbeat window");

        check(health(true, 52_544, 0, false) == STALE, "normal timeout stays at 50 s outside private standby");
        check(health(true, 52_544, 52_545, true) == FRESH, "concurrent pong");
        check(health(false, 52_544, 52_500, true) == DETACHED, "disconnected sockets never get grace");
        check(health(true, 90_000, -1, true) == STALE, "missing proof must never count as connected");

        var thaw = new RelayCommandRetryState();
        long session = thaw.configure("agent");
        check(!thaw.shouldRecover(session, 45_000, health(true, 45_000, 0, false), false, false),
                "two missed ticks must not disrupt a live connection");
        check(thaw.shouldRecover(session, 486_000, health(true, 486_000, 0, true), false, false),
                "first tick after vendor thaw must replace an expired channel even without SCREEN_ON");
        check(!thaw.shouldRecover(session, 486_001, DETACHED, true, false),
                "device idle and user present callbacks must not cancel a fresh handshake");
        check(thaw.shouldRecover(session, 486_002, FRESH, false, true), "real handover must win");
        check(!thaw.shouldRecover(session, 550_000, FRESH, true, false),
                "healthy connection survives resume");
        check(thaw.shouldRecover(session, 550_000, DETACHED, true, false),
                "network recovery interrupts an outstanding retry");
        long generation = thaw.configure("replacement");
        check(thaw.shouldRecover(generation, 550_001, DETACHED, true, false), "scope changes reset recovery debounce");
        check(!thaw.shouldRecover(session, 551_000, DETACHED, true, true), "late callbacks cannot disturb the replacement");

        var held = new AtomicInteger();
        var released = new AtomicInteger();
        var power = new RelayPowerLease(ms -> {
            check(ms > 0 && ms <= 120_000, "unbounded wake lock");
            held.incrementAndGet();
        }, released::incrementAndGet, 90_000);
        power.ensure(1); power.ensure(1500);
        check(held.get()==1, "no reacquire per audio frame");
        power.ensure(85_000);
        check(held.get()==2, "renew running call before expiry");
        power.close(); power.close(); power.ensure(91_000);
        check(released.get()==1 && held.get()==2, "release once and ignore late frames");
        try (var denied = new RelayPowerLease(ms -> { throw new SecurityException(); },
                () -> { throw new AssertionError("not held"); }, 20_000)) {
            denied.ensure(10);
        }
        System.out.println("RelayStandbyTests passed");
    }
}
