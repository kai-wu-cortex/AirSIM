package com.airsim.phonecontrol;

import android.content.Context;
import android.content.SharedPreferences;
import java.util.*;
import org.json.*;

/** Local UI state only; separate from StandaloneSMSStore and Relay receipt queues. */
final class LocalPhoneStore {
  private static final Object LOCK = new Object();
  private final SharedPreferences prefs;

  LocalPhoneStore(Context context) {
    prefs = context.getSharedPreferences("local_phone_ui", Context.MODE_PRIVATE);
  }

  /** A provider failure must not hide local sends or bring back deleted messages. */
  List<LocalPhonePresentation.Message> localHistory() {
    return visibleHistory(List.of());
  }

  List<LocalPhonePresentation.Message> visibleHistory(List<LocalPhonePresentation.Message> system) {
    synchronized (LOCK) {
      Set<String> ids = new HashSet<>();
      for (var row : system) ids.add(row.id());
      var linked = links();
      var hidden = hidden();
      var pending = outgoing();
      pending.removeIf(row -> ids.contains(linked.get(row.id())) || hidden.contains(linked.get(row.id())));
      var rows = new ArrayList<>(system);
      rows.addAll(drafts());
      var merged = LocalPhonePresentation.merge(rows, pending);
      merged.removeIf(row -> hidden.contains(row.id()));
      return merged;
    }
  }

  List<LocalPhonePresentation.Message> outgoing() {
    synchronized (LOCK) {
      List<LocalPhonePresentation.Message> result = new ArrayList<>();
      JSONArray rows = rows();
      for (int i = 0; i < rows.length(); i++) {
        JSONObject row = rows.optJSONObject(i);
        if (row == null) continue;
        String state = row.optString("state");
        if ("sending".equals(state) && System.currentTimeMillis() - row.optLong("date") > 120_000)
          state = "unconfirmed";
        result.add(
            new LocalPhonePresentation.Message(
                row.optString("id"),
                row.optString("address"),
                row.optString("body"),
                row.optLong("date"),
                2,
                true,
                row.optInt("subscription", -1),
                state));
      }
      return result;
    }
  }

  String reserve(String address, String body, String sim, int subscription, long now)
      throws Exception {
    synchronized (LOCK) {
      // Fail closed before sending when the persisted attempt ledger is corrupt.
      JSONArray rows = new JSONArray(prefs.getString("outgoing", "[]"));
      for (int i = 0; i < rows.length(); i++) {
        JSONObject row = rows.getJSONObject(i);
        if (("sending".equals(row.optString("state"))
                || "unconfirmed".equals(row.optString("state")))
            && now - row.optLong("date") < 120_000
            && LocalPhonePresentation.peer(address)
                .equals(LocalPhonePresentation.peer(row.optString("address")))
            && body.equals(row.optString("body"))
            && sim.equals(row.optString("sim")))
          throw new IllegalStateException("这条短信仍在等待确认，请勿重复发送。请先核对对方是否收到，稍后再试。");
      }
      String id = "local-" + UUID.randomUUID();
      rows.put(
          new JSONObject()
              .put("id", id)
              .put("address", address)
              .put("body", body)
              .put("date", now)
              .put("sim", sim)
              .put("subscription", subscription)
              .put("state", "sending"));
      while (rows.length() > 200) rows.remove(0);
      if (!prefs.edit().putString("outgoing", rows.toString()).commit())
        throw new IllegalStateException("无法保存发送状态，请稍后重试");
      return id;
    }
  }

  void complete(String id, boolean success) {
    synchronized (LOCK) {
      try {
        JSONArray rows = rows();
        for (int i = 0; i < rows.length(); i++) {
          JSONObject row = rows.getJSONObject(i);
          if (id.equals(row.optString("id"))) row.put("state", success ? "sent" : "unconfirmed");
        }
        prefs.edit().putString("outgoing", rows.toString()).commit();
      } catch (Exception ignored) {
        /* pending persists as unconfirmed */
      }
    }
  }

  void link(String id, String providerID) {
    synchronized (LOCK) {
      try {
        JSONArray a = rows();
        for (int i = 0; i < a.length(); i++)
          if (id.equals(a.getJSONObject(i).optString("id")))
            a.getJSONObject(i).put("provider", providerID);
        if (!prefs.edit().putString("outgoing", a.toString()).commit())
          throw new IllegalStateException("无法保存短信关联");
      } catch (Exception e) {
        throw new IllegalStateException(e);
      }
    }
  }

  Map<String, String> links() {
    synchronized (LOCK) {
      Map<String, String> result = new HashMap<>();
      JSONArray a = rows();
      for (int i = 0; i < a.length(); i++) {
        JSONObject j = a.optJSONObject(i);
        if (j != null && !j.optString("provider").isEmpty())
          result.put(j.optString("id"), j.optString("provider"));
      }
      return result;
    }
  }

  boolean locallyRead(String id) {
    synchronized (LOCK) {
      JSONArray ids = readIDs();
      for (int i = 0; i < ids.length(); i++) if (id.equals(ids.optString(i))) return true;
      return false;
    }
  }

  Set<String> readSnapshot() {
    synchronized (LOCK) {
      Set<String> ids = new HashSet<>();
      JSONArray values = readIDs();
      for (int i = 0; i < values.length(); i++) ids.add(values.optString(i));
      return ids;
    }
  }

  void markRead(List<LocalPhonePresentation.Message> messages) {
    synchronized (LOCK) {
      LinkedHashSet<String> ids = new LinkedHashSet<>();
      JSONArray old = readIDs();
      for (int i = 0; i < old.length(); i++) ids.add(old.optString(i));
      for (var message : messages) if (message.type() == 1) ids.add(message.id());
      while (ids.size() > 2000) ids.remove(ids.iterator().next());
      JSONArray value = new JSONArray();
      for (String id : ids) value.put(id);
      prefs.edit().putString("read_ids", value.toString()).apply();
    }
  }

  String draft(String peer) {
    synchronized (LOCK) {
      return prefs.getString(LocalMessagingPolicy.draftKey(peer), "");
    }
  }

  void draft(String peer, String body) {
    synchronized (LOCK) {
      prefs
          .edit()
          .putString(LocalMessagingPolicy.draftKey(peer), body)
          .putLong("draft-date:" + LocalPhonePresentation.peer(peer), System.currentTimeMillis())
          .apply();
    }
  }

  List<LocalPhonePresentation.Message> drafts() {
    synchronized (LOCK) {
      List<LocalPhonePresentation.Message> result = new ArrayList<>();
      for (var e : prefs.getAll().entrySet()) {
        if (!e.getKey().startsWith("draft:")
            || !(e.getValue() instanceof String body)
            || body.isEmpty()) continue;
        String peer = e.getKey().substring(6);
        if (peer.isEmpty()) continue;
        result.add(
            new LocalPhonePresentation.Message(
                e.getKey(),
                peer,
                "[草稿] " + body,
                prefs.getLong("draft-date:" + peer, 0),
                3,
                true,
                -1,
                "draft"));
      }
      return result;
    }
  }

  void state(String id, String state) {
    synchronized (LOCK) {
      try {
        JSONArray values = rows();
        for (int i = 0; i < values.length(); i++)
          if (id.equals(values.getJSONObject(i).optString("id")))
            values.getJSONObject(i).put("state", state);
        prefs.edit().putString("outgoing", values.toString()).commit();
      } catch (Exception error) {
        throw new IllegalStateException("无法保存短信状态", error);
      }
    }
  }

  Set<String> hidden() {
    synchronized (LOCK) {
      Set<String> result = new LinkedHashSet<>();
      try {
        JSONArray a = new JSONArray(prefs.getString("hidden_ids", "[]"));
        for (int i = 0; i < a.length(); i++) result.add(a.getString(i));
      } catch (Exception ignored) {
      }
      return result;
    }
  }

  void hide(String id) {
    synchronized (LOCK) {
      Set<String> ids = hidden();
      ids.add(id);
      while (ids.size() > 2000) ids.remove(ids.iterator().next());
      JSONArray a = new JSONArray();
      for (String value : ids) a.put(value);
      prefs.edit().putString("hidden_ids", a.toString()).apply();
    }
  }

  private JSONArray rows() {
    try {
      return new JSONArray(prefs.getString("outgoing", "[]"));
    } catch (Exception e) {
      return new JSONArray();
    }
  }

  private JSONArray readIDs() {
    try {
      return new JSONArray(prefs.getString("read_ids", "[]"));
    } catch (Exception e) {
      return new JSONArray();
    }
  }
}
