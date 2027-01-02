package android.content;

import java.util.concurrent.CountDownLatch;

public abstract class BroadcastReceiver {
    public static final class PendingResult {
        public final CountDownLatch finished = new CountDownLatch(1);
        private final int code;

        PendingResult(int code) { this.code = code; }
        public void finish() { finished.countDown(); }
    }

    private PendingResult pending;

    public PendingResult beginBroadcast(int code) { return pending = new PendingResult(code); }
    public int getResultCode() { return pending == null ? 0 : pending.code; }

    public PendingResult goAsync() {
        PendingResult result = pending;
        pending = null;
        return result;
    }

    public abstract void onReceive(Context context, Intent intent);
}
