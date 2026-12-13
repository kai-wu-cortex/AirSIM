package com.airsim.phonecontrol;

import android.content.*;
import java.util.concurrent.*;

public final class DefaultMMSReceiver extends BroadcastReceiver {
  private static final ExecutorService WORK = Executors.newSingleThreadExecutor();

  @Override
  public void onReceive(Context c, Intent i) {
    if (!DefaultSMSRole.held(c)
        || i == null
        || !"android.provider.Telephony.WAP_PUSH_DELIVER".equals(i.getAction())) return;
    byte[] data = i.getByteArrayExtra("data");
    if (data == null || data.length > LocalMMS.LIMIT) return;
    Context app = c.getApplicationContext();
    PendingResult result = goAsync();
    WORK.execute(
        () -> {
          try {
            LocalMMS.notification(app, data, LocalSubscriptions.from(i));
          } catch (Exception e) {
            BridgeLog.error("local_mms_notification_failed", e);
          } finally {
            result.finish();
          }
        });
  }
}
