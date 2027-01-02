package com.airsim.phonecontrol;

import android.content.*;
import java.util.concurrent.*;

public final class LocalSMSResultReceiver extends BroadcastReceiver {
  private static final ExecutorService WORK = Executors.newSingleThreadExecutor();

  @Override
  public void onReceive(Context c, Intent i) {
    // goAsync() detaches the pending result from this receiver.
    int code = getResultCode();
    PendingResult p = goAsync();
    Context app = c.getApplicationContext();
    WORK.execute(
        () -> {
          try {
            LocalSMSDispatcher.result(app, i, code);
          } catch (Exception e) {
            BridgeLog.error("local_sms_receipt_failed", e);
          } finally {
            p.finish();
          }
        });
  }
}
