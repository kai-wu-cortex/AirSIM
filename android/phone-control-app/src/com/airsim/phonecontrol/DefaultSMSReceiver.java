package com.airsim.phonecontrol;

import android.content.*;
import android.provider.Telephony;
import android.telephony.*;
import java.util.concurrent.*;

/** SMS_DELIVER persists the system inbox; SMS_RECEIVED keeps the existing host event path. */
public final class DefaultSMSReceiver extends BroadcastReceiver {
  private static final ExecutorService WRITES = Executors.newSingleThreadExecutor();

  @Override
  public void onReceive(Context context, Intent intent) {
    if (intent == null
        || !Telephony.Sms.Intents.SMS_DELIVER_ACTION.equals(intent.getAction())
        || !DefaultSMSRole.held(context)) return;
    PendingResult pending = goAsync();
    Context app = context.getApplicationContext();
    WRITES.execute(
        () -> {
          try {
            SmsMessage[] parts = Telephony.Sms.Intents.getMessagesFromIntent(intent);
            if (parts == null || parts.length == 0) return;
            String sender = parts[0].getOriginatingAddress();
            if (sender == null) sender = "未知号码";
            StringBuilder body = new StringBuilder();
            for (SmsMessage part : parts)
              if (part.getMessageBody() != null) body.append(part.getMessageBody());
            String content = SMSNotificationFallback.unpad(body.toString());
            if (content.isEmpty()) return;
            int sub = LocalSubscriptions.incoming(app, intent.getExtras()).subscriptionId();
            long date = parts[0].getTimestampMillis();
            if (date <= 0) date = System.currentTimeMillis();
            if (LocalSMSProvider.incoming(app, sender, content, date, sub))
              LocalSMSNotifications.show(app, sender, content, sub);
          } catch (Exception e) {
            pending.setResultCode(android.provider.Telephony.Sms.Intents.RESULT_SMS_GENERIC_ERROR);
            BridgeLog.error("local_sms_inbox_write_failed", e);
            LocalSMSNotifications.show(app, "AirSIM", "短信写入失败，请打开 AirSIM 检查存储与默认短信设置");
          } finally {
            pending.finish();
          }
        });
  }
}
