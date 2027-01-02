package com.airsim.phonecontrol;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.TimeUnit;

public final class LocalSMSResultReceiverTests {
    private static void check(BroadcastReceiver receiver, String channel, int code) throws Exception {
        var intent = new Intent("fixture");
        var pending = receiver.beginBroadcast(code);
        receiver.onReceive(new Context(), intent);
        if (!pending.finished.await(2, TimeUnit.SECONDS)) throw new AssertionError("receipt not finished");
        int actual = intent.getIntExtra(channel, Integer.MIN_VALUE);
        if (actual != code)
            throw new AssertionError(channel + " expected receipt " + code + ", got " + actual);
    }

    public static void main(String[] args) throws Exception {
        var work = LocalSMSResultReceiver.class.getDeclaredField("WORK");
        work.setAccessible(true);
        try {
            for (int code : new int[] {-1, 4}) { // Activity.RESULT_OK and a nonzero failure
                check(new LocalSMSResultReceiver(), "sms", code);
                check(new LocalMMSResultReceiver(), "mms", code);
            }
        } finally {
            ((ExecutorService) work.get(null)).shutdownNow();
        }
        System.out.println("LocalSMSResultReceiverTests passed");
    }
}

final class LocalSMSDispatcher {
    static void result(Context context, Intent receipt, int resultCode) {
        receipt.putExtra("sms", resultCode);
    }
}

final class LocalMMS {
    static void result(Context context, Intent receipt, int resultCode) {
        receipt.putExtra("mms", resultCode);
    }

    static void processingFailed(Context context, Intent receipt) {}
}

final class LocalSMSNotifications {
    static void show(Context context, String peer, String text) {}
}
