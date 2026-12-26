package com.airsim.phonecontrol;

import android.Manifest;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Bundle;
import android.telephony.SubscriptionInfo;
import android.telephony.SubscriptionManager;
import java.util.List;
import org.json.JSONException;
import org.json.JSONObject;

/** Resolve the receiving line at delivery time. The outgoing default is never evidence of receipt. */
final class LocalSubscriptions {
  private static final int MISSING = -1;
  private static final int CONFLICT = -2;
  private static final Incoming UNKNOWN = new Incoming(MISSING, "", "", "");

  record Incoming(int subscriptionId, String slot, String number, String carrier) {
    JSONObject event(String eventId, String deliveryId, String sender, String body, String timestamp)
        throws JSONException {
      JSONObject value = new JSONObject(WireJson.smsEvent(eventId, deliveryId, sender, body, timestamp, slot));
      if (subscriptionId >= 0 && !slot.isEmpty()) value.put("sim_sub_id", subscriptionId);
      if (!number.isEmpty()) value.put("sim_number", number);
      if (!carrier.isEmpty()) value.put("sim_carrier", carrier);
      return value;
    }
  }

  static int from(Intent intent) {
    return Math.max(MISSING, subscription(intent == null ? null : intent.getExtras()));
  }

  static Incoming incoming(Context context, Bundle extras) {
    if (extras == null) return UNKNOWN;
    try {
      int slot = index(extras, 8, SubscriptionManager.EXTRA_SLOT_INDEX, "slot", "slot_id",
          "slotId", "slotIndex", "slot_index", "simSlot", "sim_slot", "simSlotIndex",
          "sim_slot_index", "android.telephony.extra.SIM_SLOT_INDEX");
      // Only explicitly local line numbers qualify. The SMS address, notification
      // title and numbers in the text all refer to other parties.
      String line = "";
      for (String key : new String[]{"sim_number", "simNumber", "line1_number", "line1Number",
          "recipient_number", "recipientNumber"}) {
        Object value = extras.get(key);
        if (!(value instanceof CharSequence text)) continue;
        String next = SMSNotificationFallback.lineNumberKey(text.toString());
        if (next.isEmpty()) continue;
        if (!line.isEmpty() && !line.equals(next)) return UNKNOWN;
        line = next;
      }
      return resolve(context, subscription(extras), slot, line);
    } catch (RuntimeException malformed) {
      // A malformed OEM extra must not prevent SMS delivery.
      return UNKNOWN;
    }
  }

  static Incoming incoming(Context context, int subscriptionId) {
    return validSubscription(subscriptionId) ? resolve(context, subscriptionId, MISSING, "") : UNKNOWN;
  }

  private static int subscription(Bundle extras) {
    return index(extras, SubscriptionManager.DEFAULT_SUBSCRIPTION_ID,
        SubscriptionManager.EXTRA_SUBSCRIPTION_INDEX, "subscription", "subscription_id",
        "subscriptionId", "sub_id", "subId", "android.telephony.extra.SUBSCRIPTION_ID",
        "android.telephony.extra.SUB_ID");
  }

  // Android's DEFAULT_SUBSCRIPTION_ID is a routing request, not a real sub ID.
  // Do not truncate floats, wrap longs or let a stale alias win by key order.
  private static int index(Bundle extras, int limit, String... keys) {
    if (extras == null) return MISSING;
    int found = MISSING;
    for (String key : keys) {
      Object raw = extras.get(key);
      long value;
      if (raw instanceof Integer || raw instanceof Long || raw instanceof Short || raw instanceof Byte) {
        value = ((Number) raw).longValue();
      } else if (raw instanceof String text) {
        try {
          value = Long.parseLong(text.trim());
        } catch (NumberFormatException invalid) {
          continue;
        }
      } else continue;
      if (value < 0 || value >= limit) continue;
      if (found >= 0 && found != value) return CONFLICT;
      found = (int) value;
    }
    return found;
  }

  private static Incoming resolve(Context context, int sub, int slot, String line) {
    if (sub == CONFLICT || slot == CONFLICT || (sub < 0 && slot < 0 && line.isEmpty())) return UNKNOWN;
    int mapped = slotIndex(sub);
    if (slot >= 0 && mapped >= 0 && slot != mapped) return UNKNOWN;
    try {
      SubscriptionManager manager = context.getSystemService(SubscriptionManager.class);
      List<SubscriptionInfo> active = manager == null ? null : manager.getActiveSubscriptionInfoList();
      if (active != null) {
        Incoming match = null;
        for (SubscriptionInfo info : active) {
          if (info == null) continue;
          int id = info.getSubscriptionId();
          int position = info.getSimSlotIndex();
          if (!validSubscription(id) || position < 0 || position >= 8) continue;
          boolean byIndex = id == sub || position == slot;
          if (!byIndex && line.isEmpty()) continue;
          String number = number(context, manager, info);
          boolean byLine = !line.isEmpty() && line.equals(SMSNotificationFallback.lineNumberKey(number));
          if (!byIndex && !byLine) continue;
          // Any disagreement (including a number pointing to another active
          // subscription) is ambiguous. Never select the first visible SIM.
          int current = sub == id ? mapped : slotIndex(id);
          if (match != null || (sub >= 0 && sub != id) || (slot >= 0 && slot != position)
              || (current >= 0 && current != position)
              || (!line.isEmpty() && !number.isEmpty() && !byLine)) return UNKNOWN;
          CharSequence carrier = info.getCarrierName();
          match = new Incoming(id, slotLabel(position), number,
              carrier == null ? "" : carrier.toString().trim());
        }
        return match == null ? UNKNOWN : match;
      }
    } catch (RuntimeException denied) {
      // Restricted devices can expose the slot but no subscriber metadata.
    }
    // An unverified ID 0 is a common provider placeholder. It is valid only
    // when reported by the active list. Never turn it into a default SIM.
    if (sub == 0) sub = MISSING;
    if (slot < 0 && sub > 0) slot = mapped;
    if (slot >= 0 && mapped < 0) sub = MISSING;
    return new Incoming(sub, slotLabel(slot), "", "");
  }

  private static String number(Context context, SubscriptionManager manager, SubscriptionInfo info) {
    try {
      if (context.checkSelfPermission(Manifest.permission.READ_PHONE_NUMBERS)
          != PackageManager.PERMISSION_GRANTED) return "";
      String value = Build.VERSION.SDK_INT >= 33
          ? manager.getPhoneNumber(info.getSubscriptionId()) : info.getNumber();
      return SMSNotificationFallback.lineNumberKey(value).isEmpty()
          ? "" : SMSNotificationFallback.phoneNumber(value);
    } catch (RuntimeException denied) {
      return "";
    }
  }

  private static boolean validSubscription(int id) {
    return id >= 0 && id < SubscriptionManager.DEFAULT_SUBSCRIPTION_ID;
  }

  private static int slotIndex(int id) {
    if (!validSubscription(id)) return MISSING;
    try {
      int slot = SubscriptionManager.getSlotIndex(id);
      return slot >= 0 && slot < 8 ? slot : MISSING;
    } catch (RuntimeException ignored) {
      return MISSING;
    }
  }

  private static String slotLabel(int slot) {
    return slot >= 0 && slot < 8 ? "SIM " + (slot + 1) : "";
  }
}
