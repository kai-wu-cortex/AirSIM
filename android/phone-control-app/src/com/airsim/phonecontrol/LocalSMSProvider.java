package com.airsim.phonecontrol;

import android.content.*;
import android.database.Cursor;
import android.net.Uri;
import android.provider.Telephony;
import java.util.*;

/** Only user-selected default SMS handler writes system SMS. Never consumes an Agent queue. */
final class LocalSMSProvider {
  static Uri outgoing(Context c, String peer, String body, int sub, long date) {
    DefaultSMSRole.require(c);
    ContentValues v = new ContentValues();
    v.put("address", peer);
    v.put("body", body);
    v.put("date", date);
    v.put("read", 1);
    v.put("seen", 1);
    v.put("sub_id", sub);
    v.put("type", 4);
    v.put("status", 32);
    Uri uri = c.getContentResolver().insert(Telephony.Sms.Outbox.CONTENT_URI, v);
    if (uri == null) throw new IllegalStateException("无法保存待发短信");
    return uri;
  }

  static void sent(Context c, Uri row, String state, int error) {
    if (!DefaultSMSRole.held(c)) return;
    ContentValues v = new ContentValues();
    v.put("type", "failed".equals(state) ? 5 : 2);
    v.put(
        "status",
        "delivered".equals(state)
            ? 0
            : ("failed".equals(state) || "undelivered".equals(state)) ? 64 : 32);
    v.put("error_code", error);
    c.getContentResolver().update(row, v, null, null);
  }

  static boolean incoming(Context c, String sender, String body, long date, int sub) {
    DefaultSMSRole.require(c);
    try (Cursor q =
        c.getContentResolver()
            .query(
                Telephony.Sms.Inbox.CONTENT_URI,
                new String[] {"_id"},
                "address=? AND date=? AND body=? AND sub_id=?",
                new String[] {sender, Long.toString(date), body, Integer.toString(sub)},
                null)) {
      if (q != null && q.moveToFirst()) return false;
    }
    ContentValues v = new ContentValues();
    v.put("address", sender);
    v.put("body", body);
    v.put("date", date);
    v.put("date_sent", date);
    v.put("read", 0);
    v.put("seen", 0);
    v.put("sub_id", sub);
    if (c.getContentResolver().insert(Telephony.Sms.Inbox.CONTENT_URI, v) == null)
      throw new IllegalStateException("短信收件箱写入失败");
    return true;
  }

  static synchronized void agentSent(Context c, AgentCommand command, int sub, long startedAt) {
    if (!DefaultSMSRole.held(c)) return;
    android.content.SharedPreferences prefs =
        c.getSharedPreferences("local_remote_sms_history", Context.MODE_PRIVATE);
    if (prefs.contains(command.id)) return;
    Uri saved = null;
    try (Cursor q =
        c.getContentResolver()
            .query(
                Telephony.Sms.Sent.CONTENT_URI,
                new String[] {"_id", "address"},
                "body=? AND sub_id=? AND date>=?",
                new String[] {command.message, Integer.toString(sub), Long.toString(startedAt)},
                "date DESC")) {
      if (q != null)
        while (q.moveToNext())
          if (LocalPhonePresentation.peer(command.number)
              .equals(LocalPhonePresentation.peer(q.getString(1)))) {
            saved = ContentUris.withAppendedId(Telephony.Sms.CONTENT_URI, q.getLong(0));
            break;
          }
    }
    if (saved == null) {
      saved =
          outgoing(
              c,
              SMSPayloadPolicy.normalizeDestination(command.number),
              command.message,
              sub,
              startedAt);
      sent(c, saved, "sent", 0);
    }
    if (!prefs.edit().putString(command.id, saved.toString()).commit())
      throw new IllegalStateException("无法保存远程短信记录关联");
  }

  static void read(Context c, List<LocalPhonePresentation.Message> rows) {
    if (!DefaultSMSRole.held(c)) return;
    ContentValues v = new ContentValues();
    v.put("read", 1);
    v.put("seen", 1);
    for (var row : rows)
      if (!row.read() && row.type() == 1 && row.id().startsWith("sms-"))
        c.getContentResolver()
            .update(
                ContentUris.withAppendedId(
                    Telephony.Sms.CONTENT_URI, LocalMessagingPolicy.providerID(row.id())),
                v,
                null,
                null);
  }

  static void readMMS(Context c, List<LocalPhonePresentation.Message> rows) {
    if (!DefaultSMSRole.held(c)) return;
    ContentValues v = new ContentValues();
    v.put("read", 1);
    v.put("seen", 1);
    for (var row : rows)
      if (row.type() == 1 && !row.read() && row.id().matches("mms-[0-9]+"))
        c.getContentResolver()
            .update(
                ContentUris.withAppendedId(
                    Telephony.Mms.CONTENT_URI, Long.parseLong(row.id().substring(4))),
                v,
                null,
                null);
  }

  static void delete(Context c, LocalPhonePresentation.Message message) {
    DefaultSMSRole.require(c);
    if (message.id().startsWith("sms-"))
      c.getContentResolver()
          .delete(
              ContentUris.withAppendedId(
                  Telephony.Sms.CONTENT_URI, LocalMessagingPolicy.providerID(message.id())),
              null,
              null);
    if (message.id().matches("mms-[0-9]+"))
      c.getContentResolver()
          .delete(
              ContentUris.withAppendedId(
                  Telephony.Mms.CONTENT_URI, Long.parseLong(message.id().substring(4))),
              null,
              null);
    if (message.state().equals("mms_pending"))
      LocalMMS.prefs(c).edit().remove(message.id()).commit();
    LocalPhoneStore store = new LocalPhoneStore(c);
    store.hide(message.id());
    for (var local : store.outgoing())
      if (local.body().equals(message.body())
          && LocalPhonePresentation.peer(local.address())
              .equals(LocalPhonePresentation.peer(message.address()))
          && Math.abs(local.date() - message.date()) < 120000
          && (local.subscription() < 0
              || message.subscription() < 0
              || local.subscription() == message.subscription())) store.hide(local.id());
  }
}
