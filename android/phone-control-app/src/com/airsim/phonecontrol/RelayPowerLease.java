package com.airsim.phonecontrol;

import java.util.function.LongConsumer;

/** A bounded, non-reference-counted CPU lease. Only ongoing work can renew it. */
final class RelayPowerLease implements AutoCloseable {
    private final LongConsumer acquire;
    private final Runnable release;
    private final long timeout;
    private boolean acquired, closed;
    private long renewAt;

    RelayPowerLease(LongConsumer acquire, Runnable release, long timeout) {
        this.acquire = acquire;
        this.release = release;
        this.timeout = timeout;
    }

    synchronized void ensure(long now) {
        if (closed || now < renewAt) return;
        try {
            acquire.accept(timeout);
            acquired = true;
            renewAt = now + timeout / 2;
        } catch (RuntimeException unavailable) {
            // A rejected power request must not prevent a call, or retry at 50 Hz.
            renewAt = now + timeout / 2;
        }
    }

    @Override public synchronized void close() {
        if (closed) return;
        closed = true;
        if (acquired) try { release.run(); } catch (RuntimeException expired) { /* Timed out. */ }
    }
}
