package com.airsim.phonecontrol;

import android.content.SharedPreferences;

public final class SMSInboxCatchUpTests {
    private static final long NOW = 1_800_000_000_000L;
    private static final long DAY = 86_400_000L;
    private static final long RECENT = NOW - 60_000L;
    private static final long OLD = NOW - DAY;
    private static final SMSInboxCatchUp.Delivery NO_DELIVERY = arrival -> {
        throw new AssertionError("history must not reach the delivery queue");
    };

    private static void check(boolean ok, String message) {
        if (!ok) throw new AssertionError(message);
    }

    public static void main(String[] args) throws Exception {
        for (boolean shell : new boolean[]{false, true}) {
            initialAndSteady(shell);
            resumeBatch(shell);
            retryFailure(shell);
        }
        separateViews();
        preserveNewerLocalScan();
        System.out.println("SMS inbox catch-up tests passed: restored history, migration, offline receipt, "
                + "batch restart, failure, provider and shell visibility");
    }

    private static void initialAndSteady(boolean shell) throws Exception {
        SharedPreferences state = new SharedPreferences();
        state.edit().putLong("last_inbox_id", 10)
                .putBoolean("shizuku_caught_up_v1", true)
                .putLong("shizuku_catch_up_cutoff_v1", NOW - 10 * DAY).commit();
        SMSInboxCatchUp first = new SMSInboxCatchUp(state, shell, NOW);
        check(first.afterID() == 10, "legacy ID retained");
        check(first.cutoff() == NOW - 900_000L, "legacy first-scan cutoff must not persist");
        check(!first.process(11, OLD, RECENT, NO_DELIVERY), "received date wins over newer sent date");
        check(first.afterID() == 11, "suppressed rows still advance cursor");
        check(first.process(12, RECENT, OLD, at -> at == RECENT), "recent arrival with old carrier date");
        check(first.process(13, 0, RECENT, at -> at == RECENT), "sent time fallback");
        check(!first.process(14, 0, 0, NO_DELIVERY), "missing dates");
        check(first.process(15, first.cutoff(), 0, at -> true), "inclusive cutoff");
        check(!first.process(16, first.cutoff() - 1, 0, NO_DELIVERY), "before cutoff");
        first.finishPage(6, 100);

        SMSInboxCatchUp resumed = new SMSInboxCatchUp(state, shell, NOW + 2 * DAY);
        check(resumed.afterID() == 16, "cursor survives restart");
        check(!resumed.process(17, OLD, OLD, NO_DELIVERY), "restored old row with new ID after catch-up");
        check(!resumed.process(18, 0, 0, NO_DELIVERY), "no valid dates after catch-up");
        check(resumed.process(19, NOW + 1000, OLD, at -> true), "actual messages received while offline");
        check(resumed.process(20, NOW - 5000, OLD, at -> true), "insertion racing a scan");
        resumed.finishPage(4, 100);
        SMSInboxCatchUp next = new SMSInboxCatchUp(state, shell, NOW + 3 * DAY);
        check(!next.process(21, NOW + DAY, OLD, NO_DELIVERY), "a later complete scan moves the window");
        check(!next.process(21, NOW + 3 * DAY, OLD, NO_DELIVERY), "the same ID cannot repeat");
        next.finishPage(2, 100);
    }

    private static void resumeBatch(boolean shell) throws Exception {
        SharedPreferences state = new SharedPreferences();
        SMSInboxCatchUp first = new SMSInboxCatchUp(state, shell, NOW);
        for (int id = 1; id <= 100; id++) first.process(id, OLD, OLD, NO_DELIVERY);
        first.finishPage(100, 100);
        SMSInboxCatchUp second = new SMSInboxCatchUp(state, shell, NOW + DAY);
        check(second.afterID() == 100 && second.cutoff() == first.cutoff(),
                "an exact full batch must freeze the initial cutoff across days");
        check(second.process(101, RECENT, OLD, at -> true), "a later page can still deliver");
        second.finishPage(1, 100);
        SMSInboxCatchUp third = new SMSInboxCatchUp(state, shell, NOW + 2 * DAY);
        check(third.cutoff() == NOW - 30_000L, "use the start of the whole scan");
        third.finishPage(0, 100);
        SMSInboxCatchUp next = new SMSInboxCatchUp(state, shell, NOW + 3 * DAY);
        check(!next.process(102, NOW + DAY, OLD, NO_DELIVERY), "empty complete scans update the floor");
    }

    private static void retryFailure(boolean shell) throws Exception {
        SharedPreferences state = new SharedPreferences();
        SMSInboxCatchUp first = new SMSInboxCatchUp(state, shell, NOW);
        try {
            first.process(70, RECENT, 0, at -> { throw new java.io.IOException("queue unavailable"); });
            throw new AssertionError("delivery failure must propagate");
        } catch (java.io.IOException expected) {}
        SMSInboxCatchUp retry = new SMSInboxCatchUp(state, shell, NOW + DAY);
        check(retry.afterID() == -1 && retry.cutoff() == first.cutoff(), "failed delivery can be retried");
        check(retry.process(70, RECENT, 0, at -> true), "retry after restart");
        state.failCommit = true;
        try {
            retry.finishPage(1, 100);
            throw new AssertionError("failed save should propagate");
        } catch (IllegalStateException expected) {}
        state.failCommit = false;
        SMSInboxCatchUp pending = new SMSInboxCatchUp(state, shell, NOW + 2 * DAY);
        check(pending.afterID() == -1 && pending.cutoff() == first.cutoff(), "no partial progress on save failure");
    }

    private static void preserveNewerLocalScan() throws Exception {
        SharedPreferences state = new SharedPreferences();
        SMSInboxCatchUp shell = new SMSInboxCatchUp(state, true, NOW);
        shell.process(10, RECENT, OLD, at -> true);
        shell.finishPage(1, 1);
        SMSInboxCatchUp local = new SMSInboxCatchUp(state, false, NOW + DAY);
        local.process(12, NOW + DAY, OLD, at -> true);
        local.finishPage(1, 100);
        SMSInboxCatchUp resumed = new SMSInboxCatchUp(state, true, NOW + 2 * DAY);
        resumed.process(13, NOW + 2 * DAY, OLD, at -> true);
        resumed.finishPage(1, 100);
        SMSInboxCatchUp next = new SMSInboxCatchUp(state, false, NOW + 2 * DAY);
        check(!next.process(14, NOW, NOW, NO_DELIVERY), "resumed shell must not rewind a later local scan");
    }

    private static void separateViews() throws Exception {
        SharedPreferences state = new SharedPreferences();
        SMSInboxCatchUp shell = new SMSInboxCatchUp(state, true, NOW);
        shell.process(10, RECENT, OLD, at -> true);
        shell.finishPage(1, 100);
        SMSInboxCatchUp local = new SMSInboxCatchUp(state, false, NOW + DAY);
        check(local.afterID() == 10, "local view inherits the complete shell cursor");
        local.process(12, NOW + DAY, OLD, at -> true);
        local.finishPage(1, 100);
        SMSInboxCatchUp next = new SMSInboxCatchUp(state, true, NOW + 2 * DAY);
        check(next.afterID() == 10, "filtered view may hide intermediate SMS");
        check(next.process(11, NOW + 1000, OLD, at -> true), "hidden message retained when shell reconnects");
        check(!next.process(13, OLD, OLD, NO_DELIVERY), "history still suppressed after switching readers");
    }
}
