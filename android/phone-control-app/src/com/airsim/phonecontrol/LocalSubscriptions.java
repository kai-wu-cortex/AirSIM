package com.airsim.phonecontrol;

import android.content.Intent;
import android.os.Bundle;
import android.telephony.SubscriptionManager;

final class LocalSubscriptions {
  static int from(Intent intent) {
    Bundle b = intent == null ? null : intent.getExtras();
    return subscription(b);
  }

  private static int subscription(Bundle b) {
    return firstIndex(b, SubscriptionManager.EXTRA_SUBSCRIPTION_INDEX,
        "subscription", "subscription_id", "sub_id");
  }

  private static int firstIndex(Bundle b, String... keys) {
    if (b == null) return -1;
    for (String key : keys) {
      Object raw = b.get(key);
      if (raw instanceof Number n) {
        long value = n.longValue();
        if (value >= 0 && value <= Integer.MAX_VALUE) return (int) value;
      }
    }
    return -1;
  }

  static String incomingSMSSlot(Bundle extras) {
    String mapped = incomingSMSSlot(subscription(extras));
    if (!mapped.isEmpty()) return mapped;
    // A subscription ID is not a zero-based slot. Only fall back to
    // explicitly named slot extras, never to a default outgoing SIM.
    return slotLabel(firstIndex(extras, SubscriptionManager.EXTRA_SLOT_INDEX, "slot", "slot_id", "slotId"));
  }

  static String incomingSMSSlot(int subscriptionID) {
    if (subscriptionID < 0) return "";
    try {
      return slotLabel(SubscriptionManager.getSlotIndex(subscriptionID));
    } catch (RuntimeException ignored) {
      return "";
    }
  }

  private static String slotLabel(int slot) {
    return slot >= 0 && slot < 8 ? "SIM " + (slot + 1) : "";
  }
}
