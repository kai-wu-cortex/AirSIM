package com.airsim.phonecontrol;

import android.app.*;
import android.content.*;
import android.net.Uri;
import android.os.Build;
import android.telephony.*;
import java.util.*;
import org.json.*;

/**
 * Durable local SMS receipts, separate from remote command acknowledgements. Never retries a send.
 */
final class LocalSMSDispatcher {
  static final Object LOCK = new Object();

  static void send(Context c, String id, String peer, String text, int sub) throws Exception {
    DefaultSMSRole.require(c);
    if (sub < 0) throw new IllegalArgumentException("请先选择短信 SIM");
    SmsManager sms = SmsManager.getSmsManagerForSubscriptionId(sub);
    ArrayList<String> parts = sms.divideMessage(text);
    if (parts == null || parts.isEmpty() || parts.size() > 100)
      throw new IllegalArgumentException("短信内容过长");
    Uri row = LocalSMSProvider.outgoing(c, peer, text, sub, System.currentTimeMillis());
    JSONObject data =
        new JSONObject()
            .put("row", row.toString())
            .put("date", System.currentTimeMillis())
            .put("parts", parts.size())
            .put("sent", new JSONObject())
            .put("delivered", new JSONObject());
    if (!prefs(c).edit().putString(id, data.toString()).commit())
      throw new IllegalStateException("无法保存短信回执状态");
    new LocalPhoneStore(c).link(id, "sms-" + ContentUris.parseId(row));
    ArrayList<PendingIntent> sent = new ArrayList<>(), delivered = new ArrayList<>();
    for (int i = 0; i < parts.size(); i++) {
      sent.add(callback(c, id, "sent", i));
      delivered.add(callback(c, id, "delivered", i));
    }
    try {
      sms.sendMultipartTextMessage(peer, null, parts, sent, delivered);
    } catch (RuntimeException e) {
      LocalSMSProvider.sent(c, row, "failed", -1);
      new LocalPhoneStore(c).state(id, "failed");
      throw e;
    }
  }

  private static SharedPreferences prefs(Context c) {
    return c.getSharedPreferences("local_sms_receipts", Context.MODE_PRIVATE);
  }

  private static PendingIntent callback(Context c, String id, String phase, int part) {
    Intent i =
        new Intent(c, LocalSMSResultReceiver.class)
            .setAction("com.airsim.phonecontrol.LOCAL_SMS_RESULT")
            .setData(
                new Uri.Builder()
                    .scheme("airsim-sms-result")
                    .authority(phase)
                    .appendPath(id)
                    .appendPath(Integer.toString(part))
                    .build());
    int flags = PendingIntent.FLAG_UPDATE_CURRENT;
    // Delivery reports need carrier-filled PDU/format extras. Recipient is an explicit private
    // receiver.
    flags |=
        "sent".equals(phase)
            ? PendingIntent.FLAG_IMMUTABLE
            : Build.VERSION.SDK_INT >= 31 ? PendingIntent.FLAG_MUTABLE : 0;
    return PendingIntent.getBroadcast(c, 0, i, flags);
  }

  static void result(Context c, Intent intent, int resultCode) throws Exception {
    synchronized (LOCK) {
      Uri uri = intent.getData();
      if (uri == null
          || !"airsim-sms-result".equals(uri.getScheme())
          || uri.getPathSegments().size() != 2) return;
      String phase = uri.getAuthority(), id = uri.getPathSegments().get(0);
      if (!id.startsWith("local-") || !("sent".equals(phase) || "delivered".equals(phase))) return;
      int part = Integer.parseInt(uri.getPathSegments().get(1));
      String raw = prefs(c).getString(id, null);
      if (raw == null) return;
      JSONObject data = new JSONObject(raw);
      int count = data.getInt("parts");
      if (part < 0 || part >= count || count > 100) return;
      JSONObject results = data.getJSONObject(phase);
      String key = Integer.toString(part);
      int value;
      if ("sent".equals(phase)) value = resultCode == Activity.RESULT_OK ? 1 : 0;
      else {
        int status = -1;
        byte[] pdu = intent.getByteArrayExtra("pdu");
        if (pdu != null) {
          SmsMessage m = SmsMessage.createFromPdu(pdu, intent.getStringExtra("format"));
          if (m != null) status = m.getStatus();
        }
        value = LocalSMSReceiptState.delivery(resultCode, status);
      }
      // Keep terminal receipts; a pending delivery report may later become terminal.
      if (results.optInt(key, -1) >= 0 || value < 0) return;
      results.put(key, value);
      int[] sent = new int[count], delivery = new int[count];
      for (int i = 0; i < count; i++) {
        sent[i] = data.getJSONObject("sent").optInt(Integer.toString(i), -1);
        delivery[i] = data.getJSONObject("delivered").optInt(Integer.toString(i), -1);
      }
      String state = LocalSMSReceiptState.reduce(sent, delivery);
      if (!prefs(c).edit().putString(id, data.toString()).commit())
        throw new IllegalStateException("无法保存短信回执");
      if (!"sending".equals(state)) {
        LocalSMSProvider.sent(
            c,
            Uri.parse(data.getString("row")),
            state,
            resultCode == Activity.RESULT_OK ? 0 : resultCode);
        new LocalPhoneStore(c).state(id, state);
      }
    }
  }
}
