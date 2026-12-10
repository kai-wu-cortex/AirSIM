package com.airsim.phonecontrol;

import android.content.*;
import java.util.concurrent.*;

public final class LocalSMSResultReceiver extends BroadcastReceiver {
  private static final ExecutorService WORK = Executors.newSingleThreadExecutor();

  @Override
  public void onReceive(Context c, Intent i) {
    PendingResult p = goAsync();
    int code = getResultCode();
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
