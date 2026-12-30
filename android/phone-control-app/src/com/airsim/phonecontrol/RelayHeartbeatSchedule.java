package com.airsim.phonecontrol;

/** Monotonic deadlines scoped to one registration. Do not replay missed beats. */
final class RelayHeartbeatSchedule {
    private static final long ACTIVE_MS = 120_000;
    private static final long QUICK_RETRY_MS = 2_000;
    // Leave room for batching, network startup and a retry before the Relay's 150 s cutoff.
    private static final long STANDBY_MS = 60_000;
    private long epoch = -1, lastSuccess = -1, retryAt, forcedAt = Long.MAX_VALUE;
    private boolean sleeping, respectCooldown, sleptSinceSuccess, quickRetryUsed;
    private long standbyGap = -1;

    private boolean select(long candidate) {
        if (candidate < epoch) return false;
        if (candidate > epoch) {
            epoch = candidate;
            lastSuccess = -1;
            quickRetryUsed = false;
            standbyGap = -1;
            sleptSinceSuccess = sleeping;
            forcedAt = Long.MAX_VALUE;
            retryAt = 0;
            respectCooldown = false;
        }
        return true;
    }

    synchronized void screenOff(boolean off) {
        sleeping = off;
        sleptSinceSuccess |= off;
    }

    synchronized long lastStandbyGap(long candidate) { return epoch == candidate ? standbyGap : -1; }

    synchronized long deadline(long candidate) {
        if (!select(candidate)) return Long.MAX_VALUE;
        long normal = lastSuccess < 0 ? 0 : lastSuccess + (sleeping ? STANDBY_MS : ACTIVE_MS);
        return Math.max(retryAt, Math.min(normal, forcedAt));
    }

    synchronized boolean due(long candidate, long now) { return now >= deadline(candidate); }

    synchronized void probe(long candidate, long now) {
        if (!sleeping || candidate != epoch || (lastSuccess >= 0 && now - lastSuccess < 45_000)) return;
        // The peer's minute can arrive a little before the local deadline.
        // Never reset a server or transport cooldown just because a frame arrived.
        forcedAt = Math.min(forcedAt, now);
    }

    synchronized void recover(long candidate, long now) {
        if (!select(candidate)) return;
        if (!respectCooldown) retryAt = 0;
        // A handover often delivers several callbacks back to back.
        forcedAt = Math.min(forcedAt, lastSuccess < 0 || now - lastSuccess >= 5_000 ? now : lastSuccess + 5_000);
    }

    synchronized void succeeded(long candidate, long now) {
        if (!select(candidate)) return;
        if (sleptSinceSuccess && lastSuccess >= 0 && now >= lastSuccess) standbyGap = now - lastSuccess;
        sleptSinceSuccess = sleeping;
        lastSuccess = now;
        quickRetryUsed = false;
        retryAt = 0;
        respectCooldown = false;
        forcedAt = Long.MAX_VALUE;
    }

    synchronized void failed(long candidate, long now, Exception error, boolean privateRelay) {
        if (!select(candidate)) return;
        boolean http = error instanceof RelayHTTPException;
        // A manual request can fail while a previous server limit is still active.
        if (!http && respectCooldown && now < retryAt) return;
        long delay = RelayHTTPException.heartbeatRetryDelay(error);
        // An active 120 s heartbeat with a transport timeout has less than the
        // normal 30 s backoff left before expiry. Never shorten an HTTP cooldown.
        if (privateRelay && !http && error instanceof java.io.IOException && !quickRetryUsed
                && lastSuccess >= 0 && now - lastSuccess >= ACTIVE_MS) {
            delay = QUICK_RETRY_MS;
            quickRetryUsed = true;
        }
        failed(candidate, now, delay, http);
    }

    synchronized void failed(long candidate, long now, long delay) { failed(candidate, now, delay, true); }

    synchronized void failed(long candidate, long now, long delay, boolean serverLimit) {
        if (!select(candidate)) return;
        retryAt = Math.max(retryAt, now + delay);
        forcedAt = retryAt;
        respectCooldown = serverLimit;
    }
}
