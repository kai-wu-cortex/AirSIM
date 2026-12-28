package com.airsim.phonecontrol;

import android.content.SharedPreferences;

/** Provider row IDs advance even when Android restores historical messages. */
final class SMSInboxCatchUp {
    private static final long INITIAL_WINDOW_MS = 15 * 60_000L;
    private static final long OVERLAP_MS = 30_000L;
    private static final String LOCAL = "provider_";
    private static final String SHELL = "shizuku_";
    private static final String ID = "inbox_id";
    private static final String STARTED = "scan_started";
    private static final String COMPLETED = "last_complete_scan_started";

    private final SharedPreferences preferences;
    private final String source;
    private final SMSInboxCursor cursor;
    private final long started;
    private final long cutoff;
    private boolean inProgress;

    SMSInboxCatchUp(SharedPreferences preferences, boolean privileged, long now) {
        this.preferences = preferences;
        source = privileged ? SHELL : LOCAL;
        // v3 shared one ID between both readers. Its shizuku_catch_up_cutoff_v1
        // described the *first* scan only, never the most recent complete view.
        cursor = new SMSInboxCursor(preferences.getLong(source + ID, preferences.getLong("last_inbox_id", -1)));
        long previous = preferences.getLong(source + COMPLETED, 0);
        long pending = preferences.getLong(source + STARTED, 0);
        inProgress = pending > 0 && pending <= now;
        started = inProgress ? pending : now;
        // Allow one poll of overlap for rows inserted just after a query. Real
        // messages received while the app was stopped remain eligible indefinitely.
        cutoff = previous > 0 && previous <= started
                ? previous - OVERLAP_MS : started - INITIAL_WINDOW_MS;
    }

    long afterID() { return cursor.value(); }
    long cutoff() { return cutoff; }

    interface Delivery {
        boolean enqueue(long receivedAt) throws Exception;
    }

    boolean process(long rowID, long receivedAt, long sentAt, Delivery delivery) throws Exception {
        if (rowID <= cursor.value()) return false;
        if (!inProgress) {
            // Freeze the window before the first delivery, including failed attempts.
            save(preferences.edit().putLong(source + STARTED, started));
            inProgress = true;
        }
        long arrival = receivedAt > 0 ? receivedAt : sentAt;
        boolean queued = arrival > 0 && arrival >= cutoff && delivery.enqueue(arrival);
        cursor.processed(rowID);
        return queued;
    }

    void finishPage(int rows, int limit) {
        SharedPreferences.Editor edit = preferences.edit().putLong(source + ID, cursor.value());
        if (rows < limit) {
            edit.putLong(source + COMPLETED, started).remove(source + STARTED);
            // The shell sees the full provider. The app's filtered view on MIUI
            // must never move the shell's cursor or close its pending window.
            if (source.equals(SHELL) && preferences.getLong(LOCAL + STARTED, 0) == 0
                    && preferences.getLong(LOCAL + COMPLETED, 0) <= started) {
                SMSInboxCatchUp local = new SMSInboxCatchUp(preferences, false, started);
                if (local.afterID() <= afterID() && local.cutoff() >= cutoff) {
                    edit.putLong(LOCAL + ID, afterID()).putLong(LOCAL + COMPLETED, started);
                }
            }
        }
        save(edit);
    }

    private static void save(SharedPreferences.Editor edit) {
        if (!edit.commit()) throw new IllegalStateException("SMS inbox progress could not be saved");
    }
}
