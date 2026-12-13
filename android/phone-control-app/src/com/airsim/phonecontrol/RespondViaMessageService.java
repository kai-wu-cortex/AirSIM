package com.airsim.phonecontrol;

import android.app.Service;
import android.content.*;
import android.os.IBinder;
import android.telephony.SubscriptionManager;
import java.util.*;
import java.util.concurrent.*;

/** System-only “reject with message” command. Uses the same durable local sender. */
public final class RespondViaMessageService extends Service {
  private static final ExecutorService WORK = Executors.newSingleThreadExecutor();

  @Override
  public IBinder onBind(Intent intent) {
    return null;
  }

  @Override
  public int onStartCommand(Intent intent, int flags, int startID) {
    if (intent == null
        || !"android.intent.action.RESPOND_VIA_MESSAGE".equals(intent.getAction())
        || intent.getData() == null
        || !DefaultSMSRole.held(this)) {
      stopSelf(startID);
      return START_NOT_STICKY;
    }
    Context app = getApplicationContext();
    String raw = intent.getData().getSchemeSpecificPart(),
        body = intent.getStringExtra(Intent.EXTRA_TEXT);
    int specified = LocalSubscriptions.from(intent);
    final int sub = specified < 0 ? SubscriptionManager.getDefaultSmsSubscriptionId() : specified;
    WORK.execute(
        () -> {
          try {
            List<String> peers = LocalMessagingPolicy.recipients(raw);
            if (body == null
                || body.trim().isEmpty()
                || body.length() > 2000
                || peers.size() != 1
                || sub < 0) throw new IllegalArgumentException("无法发送拒接回复，请选择短信 SIM");
            String id =
                new LocalPhoneStore(app)
                    .reserve(
                        peers.get(0), body, "subscription:" + sub, sub, System.currentTimeMillis());
            LocalSMSDispatcher.send(app, id, peers.get(0), body, sub);
          } catch (Exception e) {
            BridgeLog.error("local_quick_response_failed", e);
            LocalSMSNotifications.show(app, "AirSIM", "拒接短信未发送，请打开短信页检查 SIM 和发送状态");
          } finally {
            stopSelf(startID);
          }
        });
    return START_NOT_STICKY;
  }
}
