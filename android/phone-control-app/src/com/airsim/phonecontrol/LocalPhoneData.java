package com.airsim.phonecontrol;

import android.Manifest;
import android.content.Context;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.provider.CallLog;
import android.provider.Telephony;
import java.util.*;

/** System-provider reads; local default-role writes live in LocalSMSProvider. */
final class LocalPhoneData {
  record Recent(String number, String name, long date, long duration, int type, long id) {}

  static List<LocalPhonePresentation.Message> messages(Context context) {
    LocalPhoneStore store = new LocalPhoneStore(context);
    Set<String> read = store.readSnapshot();
    List<LocalPhonePresentation.Message> rows = new ArrayList<>();
    if (context.checkSelfPermission(Manifest.permission.READ_SMS)
        == PackageManager.PERMISSION_GRANTED) {
      String[] columns = {"_id", "address", "body", "date", "type", "read", "sub_id", "status"};
      try (Cursor cursor =
          context
              .getContentResolver()
              .query(Telephony.Sms.CONTENT_URI, columns, null, null, "date DESC")) {
        if (cursor != null)
          while (cursor.moveToNext() && rows.size() < 500) {
            String id = "sms-" + cursor.getLong(0),
                address = cursor.getString(1),
                body = cursor.getString(2);
            int type = cursor.getInt(4);
            if (type == 3) continue;
            rows.add(
                new LocalPhonePresentation.Message(
                    id,
                    address == null ? "未知号码" : address,
                    body == null ? "" : body,
                    cursor.getLong(3),
                    type,
                    cursor.getInt(5) != 0 || (!DefaultSMSRole.held(context) && read.contains(id)),
                    cursor.getInt(6),
                    type == 5
                        ? "failed"
                        : type == 4 || type == 6
                            ? "queued"
                            : cursor.getInt(7) == 0
                                ? "delivered"
                                : cursor.getInt(7) >= 64 ? "undelivered" : "sent"));
          }
      }
    }
    if (context.checkSelfPermission(Manifest.permission.READ_SMS)
        == PackageManager.PERMISSION_GRANTED) rows.addAll(LocalMMS.messages(context));
    rows.addAll(LocalMMS.pending(context));
    rows.addAll(store.drafts());
    Set<String> ids = new HashSet<>();
    for (var row : rows) ids.add(row.id());
    Map<String, String> links = store.links();
    List<LocalPhonePresentation.Message> local = new ArrayList<>();
    for (var row : store.outgoing()) if (!ids.contains(links.get(row.id()))) local.add(row);
    List<LocalPhonePresentation.Message> merged = LocalPhonePresentation.merge(rows, local);
    Set<String> hidden = store.hidden();
    merged.removeIf(row -> hidden.contains(row.id()));
    return merged;
  }

  static List<Recent> recents(Context context) {
    List<Recent> rows = new ArrayList<>();
    if (context.checkSelfPermission(Manifest.permission.READ_CALL_LOG)
        != PackageManager.PERMISSION_GRANTED) return rows;
    try (Cursor cursor =
        context
            .getContentResolver()
            .query(
                CallLog.Calls.CONTENT_URI,
                new String[] {"number", "name", "date", "duration", "type", "_id"},
                null,
                null,
                "date DESC")) {
      if (cursor != null)
        while (cursor.moveToNext() && rows.size() < 100)
          rows.add(
              new Recent(
                  cursor.getString(0),
                  cursor.getString(1),
                  cursor.getLong(2),
                  cursor.getLong(3),
                  cursor.getInt(4),
                  cursor.getLong(5)));
    }
    return rows;
  }

  static String simLabel(Context context, int subscription) {
    if (subscription < 0) return "";
    try {
      int slot = android.telephony.SubscriptionManager.getSlotIndex(subscription);
      return slot < 0 ? "" : "SIM " + (slot + 1);
    } catch (RuntimeException ignored) {
      return "";
    }
  }
}
