package com.airsim.phonecontrol;

import android.app.*;
import android.content.*;
import android.os.Bundle;
import java.util.*;
import java.util.concurrent.*;

/** Private notification actions acknowledge only the message IDs shown in that notification. */
public final class LocalSMSActionReceiver extends BroadcastReceiver {
  private static final ExecutorService WORK = Executors.newSingleThreadExecutor();

  @Override
  public void onReceive(Context c, Intent intent) {
    if (intent == null || intent.getData() == null || !DefaultSMSRole.held(c)) return;
    String phase = intent.getData().getAuthority(), peer = intent.getStringExtra("peer");
    if (!"reply".equals(phase) && !"read".equals(phase)) return;
    Context app = c.getApplicationContext();
    PendingResult pending = goAsync();
    WORK.execute(
        () -> {
          try {
            if ("reply".equals(phase)) {
              Bundle input = RemoteInput.getResultsFromIntent(intent);
              CharSequence reply = input == null ? null : input.getCharSequence("reply");
              int sub = intent.getIntExtra("sub", -1);
              String recipient = SMSPayloadPolicy.normalizeDestination(peer);
              if (reply == null
                  || !SMSPayloadPolicy.validBody(reply.toString())
                  || recipient.isEmpty()
                  || sub < 0) throw new IllegalArgumentException("无效的回复或 SIM");
              String id =
                  new LocalPhoneStore(app)
                      .reserve(
                          recipient,
                          reply.toString(),
                          "subscription:" + sub,
                          sub,
                          System.currentTimeMillis());
              LocalSMSDispatcher.send(app, id, recipient, reply.toString(), sub);
            }
            List<String> ids = intent.getStringArrayListExtra("ids");
            List<LocalPhonePresentation.Message> read = new ArrayList<>();
            if (ids != null)
              for (var m : LocalPhoneData.messages(app))
                if (ids.contains(m.id())
                    && LocalPhonePresentation.peer(m.address())
                        .equals(LocalPhonePresentation.peer(peer))) read.add(m);
            LocalSMSProvider.read(app, read);
            LocalSMSProvider.readMMS(app, read);
            new LocalPhoneStore(app).markRead(read);
            LocalSMSNotifications.clear(app, peer);
          } catch (Exception e) {
            BridgeLog.error("local_sms_notification_action_failed", e);
            LocalSMSNotifications.show(app, peer, "操作未完成，点按打开会话检查发送状态");
          } finally {
            pending.finish();
          }
        });
  }
}
