package com.airsim.phonecontrol;

/** One opportunity per call. Never follow a manual re-wake or an unlock. */
final class RemoteScreenPolicy {
    private static final long WAKE_WINDOW_MS = 1_500;
    private boolean off;
    private long wake = -1;
    private String candidate = "";
    private long added;
    private long requested = -1;

    synchronized void screenOff() {
        off = true;
        wake = -1;
        cancel();
    }

    synchronized void screenOn(long now) {
        if (off) wake = now;
        off = false;
    }

    synchronized void unlocked() {
        off = false;
        wake = -1;
        cancel();
    }

    synchronized void cancel() { candidate = ""; }

    synchronized void added(String id, boolean interactive, boolean locked, long now) {
        // The dialer may have woken the device just before the Telecom callback.
        boolean recentlyOff = off || (wake >= 0 && now >= wake && now - wake <= WAKE_WINDOW_MS);
        candidate = (!interactive || (locked && recentlyOff)) ? id : "";
        if (!interactive) {
            off = true;
            wake = -1;
        }
        added = now;
        requested = -1;
    }

    synchronized boolean request(String id, boolean remote, long now) {
        if (candidate.isEmpty() || !candidate.equals(id)) return false;
        if (requested >= 0) {
            if (!remote) cancel();
            return false;
        }
        if (!remote) return false;
        requested = now;
        return true;
    }

    synchronized boolean valid(String id, long now) {
        return !candidate.isEmpty() && candidate.equals(id) && requested >= 0
                && now >= requested && now - requested <= WAKE_WINDOW_MS
                && wake >= 0 && (Math.abs(wake - added) <= WAKE_WINDOW_MS
                        || Math.abs(wake - requested) <= WAKE_WINDOW_MS);
    }
}
