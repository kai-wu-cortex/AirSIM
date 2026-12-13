package com.airsim.phonecontrol;

import android.content.Intent;
import android.os.Bundle;
import android.telephony.SubscriptionManager;

final class LocalSubscriptions {
  static int from(Intent intent) {
    Bundle b = intent == null ? null : intent.getExtras();
    if (b == null) return -1;
    for (String key : new String[] {SubscriptionManager.EXTRA_SUBSCRIPTION_INDEX, "subscription"}) {
      Object raw = b.get(key);
      if (raw instanceof Number n) {
        long value = n.longValue();
        if (value >= 0 && value <= Integer.MAX_VALUE) return (int) value;
      }
    }
    return -1;
  }
}
