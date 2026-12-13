package com.airsim.phonecontrol;

import android.content.*;

public final class LocalMMSResultReceiver extends BroadcastReceiver {
  @Override
  public void onReceive(Context c, Intent i) {
    PendingResult p = goAsync();
    int code = getResultCode();
    new Thread(
            () -> {
              try {
                LocalMMS.result(c, i, code);
              } catch (Exception e) {
                LocalMMS.processingFailed(c, i);
                BridgeLog.error("local_mms_result_failed", e);
                LocalSMSNotifications.show(c, "AirSIM", "彩信处理失败，请打开 AirSIM 重试");
              } finally {
                p.finish();
              }
            },
            "local-mms-result")
        .start();
  }
}
