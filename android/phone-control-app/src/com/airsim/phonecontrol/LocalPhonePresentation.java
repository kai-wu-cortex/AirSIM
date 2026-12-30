package com.airsim.phonecontrol;

import java.text.SimpleDateFormat;
import java.util.*;

/** Presentation-only models. Never acknowledges an Agent delivery or changes a SIM default. */
final class LocalPhonePresentation {
  record Message(
      String id,
      String address,
      String body,
      long date,
      int type,
      boolean read,
      int subscription,
      String state) {}

  record ThreadRow(String key, String address, Message latest, int unread) {}

  static String peer(String value) {
    String raw = value == null ? "" : value.trim();
    if (!raw.matches("[+0-9 ()-]+")) return raw;
    String normalized = raw.replace(" ", "").replace("-", "").replace("(", "").replace(")", "");
    if (normalized.matches("\\+86[0-9]{11}")) return normalized.substring(3);
    if (normalized.matches("0086[0-9]{11}")) return normalized.substring(4);
    return normalized;
  }

  static List<ThreadRow> threads(List<Message> messages) {
    Map<String, List<Message>> groups = new LinkedHashMap<>();
    for (Message m : messages)
      groups.computeIfAbsent(peer(m.address), k -> new ArrayList<>()).add(m);
    List<ThreadRow> rows = new ArrayList<>();
    for (var entry : groups.entrySet()) {
      Message newest = Collections.max(entry.getValue(), Comparator.comparingLong(Message::date));
      int unread = 0;
      for (Message m : entry.getValue()) if (m.type == 1 && !m.read) unread++;
      rows.add(new ThreadRow(entry.getKey(), newest.address, newest, unread));
    }
    rows.sort(Comparator.comparingLong((ThreadRow row) -> row.latest.date).reversed());
    return rows;
  }

  static List<Message> merge(List<Message> system, List<Message> local) {
    List<Message> merged = new ArrayList<>(system);
    Set<String> matched = new HashSet<>();
    for (Message draft : local) {
      boolean found = false;
      if ("sent".equals(draft.state)
          || "delivered".equals(draft.state)
          || "undelivered".equals(draft.state))
        for (Message row : system) {
          if (row.type == 2
              && !matched.contains(row.id)
              && peer(row.address).equals(peer(draft.address))
              && row.body.equals(draft.body)
              && Math.abs(row.date - draft.date) < 120_000L
              && (row.subscription < 0
                  || draft.subscription < 0
                  || row.subscription == draft.subscription)) {
            matched.add(row.id);
            found = true;
            break;
          }
        }
      if (!found) merged.add(draft);
    }
    merged.sort(Comparator.comparingLong(Message::date).reversed());
    return merged;
  }

  static String simLabel(Message message, Map<Integer, String> labels) {
    if (message.subscription < 0 || message.subscription == Integer.MAX_VALUE) return "";
    return labels.getOrDefault(message.subscription, "");
  }

  static String threadTime(long date, long now) {
    Calendar value = Calendar.getInstance(), day = Calendar.getInstance();
    value.setTimeInMillis(date);
    day.setTimeInMillis(now);
    int year = day.get(Calendar.YEAR);
    if (value.get(Calendar.YEAR) == year && value.get(Calendar.DAY_OF_YEAR) == day.get(Calendar.DAY_OF_YEAR))
      return new SimpleDateFormat("HH:mm", Locale.CHINA).format(new Date(date));
    day.add(Calendar.DATE, -1);
    if (value.get(Calendar.YEAR) == day.get(Calendar.YEAR)
        && value.get(Calendar.DAY_OF_YEAR) == day.get(Calendar.DAY_OF_YEAR)) return "昨天";
    return new SimpleDateFormat(value.get(Calendar.YEAR) == year ? "M月d日" : "yy/M/d", Locale.CHINA)
        .format(new Date(date));
  }

  static String time(long date) {
    Calendar today = Calendar.getInstance(), value = Calendar.getInstance();
    value.setTimeInMillis(date);
    String pattern =
        value.get(Calendar.YEAR) == today.get(Calendar.YEAR) ? "M月d日 HH:mm" : "yyyy年M月d日 HH:mm";
    if (value.get(Calendar.YEAR) == today.get(Calendar.YEAR)
        && value.get(Calendar.DAY_OF_YEAR) == today.get(Calendar.DAY_OF_YEAR)) pattern = "HH:mm";
    return new SimpleDateFormat(pattern, Locale.CHINA).format(new Date(date));
  }

  static String stateLabel(String state) {
    return switch (state) {
      case "sending" -> "正在发送…";
      case "unconfirmed" -> "发送未确认，请先核对对方是否收到";
      case "delivered" -> "已送达";
      case "undelivered" -> "已发送，未送达";
      case "failed" -> "发送失败";
      case "queued" -> "等待发送";
      default -> "已发送";
    };
  }
}
