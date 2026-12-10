package com.airsim.phonecontrol;

import java.util.*;

/** Validates UI/provider identities separately from the remote Agent's protocol. */
final class LocalMessagingPolicy {
  static List<String> recipients(String input) {
    LinkedHashSet<String> values = new LinkedHashSet<>();
    for (String raw : (input == null ? "" : input).split("[;,\\n]+")) {
      if (raw.trim().isEmpty()) continue;
      String number = SMSPayloadPolicy.normalizeDestination(raw);
      if (number.isEmpty()) throw new IllegalArgumentException("收件人号码无效");
      values.add(number);
    }
    if (values.isEmpty() || values.size() > 20)
      throw new IllegalArgumentException("请填写 1 至 20 个有效收件人");
    return java.util.Collections.unmodifiableList(new ArrayList<>(values));
  }

  static long providerID(String id) {
    if (id == null || !id.matches("sms-[1-9][0-9]{0,17}"))
      throw new IllegalArgumentException("无效的系统短信记录");
    return Long.parseLong(id.substring(4));
  }

  static String draftKey(String peer) {
    return "draft:" + LocalPhonePresentation.peer(peer == null ? "" : peer);
  }

  static String resultState(int count, int success, int failures, boolean delivery) {
    if (count <= 0 || success + failures > count || success < 0 || failures < 0)
      throw new IllegalArgumentException("invalid receipt count");
    if (failures > 0) return "failed";
    return success == count ? (delivery ? "delivered" : "sent") : "sending";
  }
}
