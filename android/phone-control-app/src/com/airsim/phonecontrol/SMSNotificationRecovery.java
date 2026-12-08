package com.airsim.phonecontrol;

/** One bounded recovery burst shared by repeated/redelivered hidden notifications. */
final class SMSNotificationRecovery {
    interface Scheduler { void schedule(Runnable task, long delayMillis); }
    private boolean pending;

    synchronized void request(Runnable scan, Scheduler scheduler) {
        if (pending) return;
        pending = true;
        enqueue(scan, scheduler, 0);
    }

    private void enqueue(Runnable scan, Scheduler scheduler, int attempt) {
        try {
            scheduler.schedule(() -> {
                try { scan.run(); }
                finally {
                    if (attempt < 2) enqueue(scan, scheduler, attempt + 1);
                    else synchronized (this) { pending = false; }
                }
            }, attempt == 0 ? 0 : attempt == 1 ? 2_000 : 8_000);
        } catch (RuntimeException error) {
            synchronized (this) { pending = false; }
            throw error;
        }
    }
}
