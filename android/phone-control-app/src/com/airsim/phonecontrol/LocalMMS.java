package com.airsim.phonecontrol;

import android.app.*;
import android.content.*;
import android.database.Cursor;
import android.net.Uri;
import android.os.Build;
import android.provider.Telephony;
import android.telephony.*;
import com.google.android.mms.pdu.*;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.*;
import org.json.*;

/** Carrier MMS through SmsManager; attachment payloads stay on this Android device. */
final class LocalMMS {
  static final int LIMIT = 1024 * 1024;

  static byte[] bytes(InputStream in) throws IOException {
    try (in) {
      ByteArrayOutputStream out = new ByteArrayOutputStream();
      byte[] b = new byte[8192];
      int n;
      while ((n = in.read(b)) != -1) {
        if (out.size() + n > LIMIT) throw new IOException("彩信超过 1 MB 上限");
        out.write(b, 0, n);
      }
      return out.toByteArray();
    }
  }

  static String string(byte[] b) {
    return b == null ? "" : new String(b, StandardCharsets.UTF_8);
  }

  static void notification(Context c, byte[] raw, int sub) throws Exception {
    DefaultSMSRole.require(c);
    GenericPdu parsed = new PduParser(raw).parse();
    if (!(parsed instanceof NotificationInd n)) return;
    String location = string(n.getContentLocation());
    if (!location.startsWith("http://") && !location.startsWith("https://"))
      throw new IOException("无效的运营商彩信地址");
    String key =
        "mms-pending-"
            + android.util.Base64.encodeToString(
                java.security.MessageDigest.getInstance("SHA-256")
                    .digest((location + "\n" + sub).getBytes(StandardCharsets.UTF_8)),
                android.util.Base64.URL_SAFE | android.util.Base64.NO_WRAP);
    if (prefs(c).contains(key)) return;
    String from = n.getFrom() == null ? "未知号码" : n.getFrom().getString();
    JSONObject state =
        new JSONObject()
            .put("peer", from)
            .put("url", location)
            .put("sub", sub)
            .put("state", "pending")
            .put("date", System.currentTimeMillis())
            .put(
                "transaction",
                android.util.Base64.encodeToString(
                    n.getTransactionId(), android.util.Base64.NO_WRAP));
    if (!prefs(c).edit().putString(key, state.toString()).commit())
      throw new IOException("无法保存彩信通知");
    LocalSMSNotifications.show(c, from, "收到彩信，打开会话下载");
    acknowledge(c, sub, location, n.getTransactionId(), false);
  }

  static List<LocalPhonePresentation.Message> pending(Context c) {
    List<LocalPhonePresentation.Message> out = new ArrayList<>();
    for (var e : prefs(c).getAll().entrySet()) {
      try {
        JSONObject j = new JSONObject((String) e.getValue());
        if (e.getKey().startsWith("mms-pending-") && !"received".equals(j.optString("state")))
          out.add(
              new LocalPhonePresentation.Message(
                  e.getKey(),
                  j.optString("peer"),
                  "彩信 · " + ("downloading".equals(j.optString("state")) ? "正在下载" : "点按下载或重试"),
                  j.optLong("date"),
                  1,
                  false,
                  j.optInt("sub", -1),
                  "mms_pending"));
      } catch (Exception ignored) {
      }
    }
    return out;
  }

  static void download(Context c, String key) throws Exception {
    DefaultSMSRole.require(c);
    JSONObject j = new JSONObject(prefs(c).getString(key, "{}"));
    if ("downloading".equals(j.optString("state"))
        && System.currentTimeMillis() - j.optLong("started") < 120000)
      throw new IllegalStateException("彩信正在下载");
    int sub = j.optInt("sub", -1);
    if (sub < 0) sub = SubscriptionManager.getDefaultSmsSubscriptionId();
    if (sub < 0) throw new IllegalStateException("请先选择默认短信 SIM");
    String file = UUID.randomUUID() + ".pdu";
    Files.write(MMSFileProvider.file(c, file).toPath(), new byte[0]);
    j.put("sub", sub)
        .put("file", file)
        .put("state", "downloading")
        .put("started", System.currentTimeMillis());
    prefs(c).edit().putString(key, j.toString()).commit();
    Uri uri = MMSFileProvider.uri(c, file);
    try {
      SmsManager.getSmsManagerForSubscriptionId(sub)
          .downloadMultimediaMessage(c, j.getString("url"), uri, null, result(c, key, "download"));
    } catch (RuntimeException e) {
      j.put("state", "failed");
      prefs(c).edit().putString(key, j.toString()).commit();
      throw e;
    }
  }

  static void send(Context c, String id, List<String> peers, String text, Uri attachment, int sub)
      throws Exception {
    DefaultSMSRole.require(c);
    if (sub < 0) throw new IllegalArgumentException("请选择短信 SIM");
    SendReq request = new SendReq();
    for (String peer : peers) request.addTo(new EncodedStringValue(peer));
    request.setDate(System.currentTimeMillis() / 1000);
    PduBody body = new PduBody();
    if (!text.isEmpty()) {
      PduPart p = new PduPart();
      p.setContentType("text/plain".getBytes(StandardCharsets.US_ASCII));
      p.setCharset(106);
      p.setName("text.txt".getBytes(StandardCharsets.US_ASCII));
      p.setData(text.getBytes(StandardCharsets.UTF_8));
      body.addPart(p);
    }
    if (attachment != null) {
      byte[] data = bytes(c.getContentResolver().openInputStream(attachment));
      String type = c.getContentResolver().getType(attachment);
      if (type == null
          || !(type.startsWith("image/") || type.startsWith("audio/") || type.startsWith("video/")))
        throw new IllegalArgumentException("请选择图片、音频或视频");
      PduPart p = new PduPart();
      p.setContentType(type.getBytes(StandardCharsets.US_ASCII));
      p.setName("attachment".getBytes(StandardCharsets.US_ASCII));
      p.setContentId("media".getBytes(StandardCharsets.US_ASCII));
      p.setData(data);
      body.addPart(p);
    }
    request.setBody(body);
    byte[] encoded = new PduComposer(c, request).make();
    if (encoded == null || encoded.length > LIMIT) throw new IOException("彩信过大，请选择较小的附件");
    String file = UUID.randomUUID() + ".pdu";
    Files.write(MMSFileProvider.file(c, file).toPath(), encoded);
    JSONObject j =
        new JSONObject()
            .put("file", file)
            .put("peer", String.join(";", peers))
            .put("text", text)
            .put("sub", sub)
            .put("date", System.currentTimeMillis())
            .put("state", "sending");
    if (!prefs(c).edit().putString(id, j.toString()).commit()) throw new IOException("无法保存彩信发送状态");
    SmsManager.getSmsManagerForSubscriptionId(sub)
        .sendMultimediaMessage(c, MMSFileProvider.uri(c, file), null, null, result(c, id, "send"));
  }

  static PendingIntent result(Context c, String id, String phase) {
    return PendingIntent.getBroadcast(
        c,
        0,
        new Intent(c, LocalMMSResultReceiver.class)
            .setData(
                new Uri.Builder().scheme("airsim-mms").authority(phase).appendPath(id).build()),
        PendingIntent.FLAG_UPDATE_CURRENT
            | ("send".equals(phase)
                ? (Build.VERSION.SDK_INT >= 31 ? PendingIntent.FLAG_MUTABLE : 0)
                : PendingIntent.FLAG_IMMUTABLE));
  }

  static synchronized void result(Context c, Intent intent, int code) throws Exception {
    Uri uri = intent.getData();
    if (uri == null
        || !"airsim-mms".equals(uri.getScheme())
        || !new java.util.HashSet<>(java.util.Arrays.asList("send", "download", "ack"))
            .contains(uri.getAuthority())
        || uri.getPathSegments().size() != 1) return;
    String id = uri.getLastPathSegment();
    JSONObject j = new JSONObject(prefs(c).getString(id, "{}"));
    if ("received".equals(j.optString("state")) || !j.has("file")) return;
    if ("ack".equals(uri.getAuthority())) {
      Files.deleteIfExists(MMSFileProvider.file(c, j.getString("file")).toPath());
      prefs(c).edit().remove(id).commit();
      return;
    }
    if (code != Activity.RESULT_OK) {
      j.put("state", "failed");
      prefs(c).edit().putString(id, j.toString()).commit();
      if ("send".equals(uri.getAuthority())) new LocalPhoneStore(c).state(id, "failed");
      LocalSMSNotifications.show(c, j.optString("peer"), "彩信操作失败，请检查移动数据、彩信 APN 和 SIM 后重试");
      return;
    }
    byte[] raw = bytes(new FileInputStream(MMSFileProvider.file(c, j.getString("file"))));
    GenericPdu parsed = new PduParser(raw).parse();
    if ("download".equals(uri.getAuthority())) {
      if (!(parsed instanceof RetrieveConf m)) throw new IOException("彩信下载结果无法解析");
      persist(
          c,
          m.getBody(),
          m.getFrom() == null ? j.optString("peer") : m.getFrom().getString(),
          m.getTo(),
          m.getDate(),
          j.optInt("sub", -1),
          true);
      j.put("state", "received");
      LocalSMSNotifications.show(c, j.optString("peer"), "彩信已下载，点按查看");
      acknowledge(
          c,
          j.optInt("sub", -1),
          j.optString("url"),
          m.getTransactionId() == null
              ? android.util.Base64.decode(j.optString("transaction"), android.util.Base64.NO_WRAP)
              : m.getTransactionId(),
          true);
    } else {
      if (!(parsed instanceof SendReq m)) throw new IOException("彩信发送记录无效");
      String receipt =
          LocalMMSReceipt.state(
              intent.getByteArrayExtra(SmsManager.EXTRA_MMS_DATA), m.getTransactionId());
      if (!"sent".equals(receipt)) {
        j.put("state", receipt);
        prefs(c).edit().putString(id, j.toString()).commit();
        new LocalPhoneStore(c).state(id, receipt);
        LocalSMSNotifications.show(
            c,
            j.optString("peer"),
            "failed".equals(receipt) ? "运营商未接受彩信，请打开会话检查" : "彩信发送未确认，请先核对对方是否收到，勿立即重发");
        return;
      }
      Uri saved =
          persist(
              c,
              m.getBody(),
              j.optString("peer"),
              m.getTo(),
              j.optLong("date") / 1000,
              j.optInt("sub", -1),
              false);
      new LocalPhoneStore(c).link(id, "mms-" + ContentUris.parseId(saved));
      new LocalPhoneStore(c).state(id, "sent");
      j.put("state", "received");
    }
    prefs(c).edit().putString(id, j.toString()).commit();
    Files.deleteIfExists(MMSFileProvider.file(c, j.getString("file")).toPath());
  }

  private static Uri persist(
      Context c,
      PduBody body,
      String from,
      EncodedStringValue[] to,
      long date,
      int sub,
      boolean incoming)
      throws Exception {
    DefaultSMSRole.require(c);
    ContentValues v = new ContentValues();
    v.put("date", date > 0 ? date : System.currentTimeMillis() / 1000);
    v.put("msg_box", incoming ? 1 : 2);
    v.put("m_type", incoming ? 132 : 128);
    v.put("v", 18);
    v.put("ct_t", "application/vnd.wap.multipart.related");
    v.put("read", incoming ? 0 : 1);
    v.put("seen", incoming ? 0 : 1);
    v.put("sub_id", sub);
    Set<String> people = new HashSet<>();
    if (incoming) people.add(from);
    else if (to != null) for (var a : to) people.add(a.getString());
    if (people.isEmpty()) throw new IOException("彩信缺少收件人");
    v.put("thread_id", Telephony.Threads.getOrCreateThreadId(c, people));
    Uri row = c.getContentResolver().insert(Telephony.Mms.CONTENT_URI, v);
    if (row == null) throw new IOException("无法保存彩信");
    try {
      for (String person : people) {
        ContentValues address = new ContentValues();
        address.put("address", person);
        address.put("type", incoming ? 137 : 151);
        address.put("charset", 106);
        if (c.getContentResolver().insert(Uri.withAppendedPath(row, "addr"), address) == null)
          throw new IOException("彩信地址保存失败");
      }
      if (body != null)
        for (int i = 0; i < body.getPartsNum(); i++) {
          PduPart part = body.getPart(i);
          String type = string(part.getContentType());
          ContentValues values = new ContentValues();
          values.put("ct", type);
          values.put("chset", part.getCharset());
          if (type.startsWith("text/"))
            values.put(
                "text",
                new String(
                    part.getData() == null ? new byte[0] : part.getData(),
                    part.getCharset() == 0
                        ? "UTF-8"
                        : CharacterSets.getMimeName(part.getCharset())));
          Uri target = c.getContentResolver().insert(Uri.withAppendedPath(row, "part"), values);
          if (target == null) throw new IOException("彩信附件保存失败");
          if (!type.startsWith("text/"))
            try (OutputStream out = c.getContentResolver().openOutputStream(target)) {
              if (part.getData() != null) out.write(part.getData());
            }
        }
    } catch (Exception e) {
      c.getContentResolver().delete(row, null, null);
      throw e;
    }
    return row;
  }

  static List<LocalPhonePresentation.Message> messages(Context c) {
    List<LocalPhonePresentation.Message> rows = new ArrayList<>();
    try (Cursor q =
        c.getContentResolver()
            .query(
                Telephony.Mms.CONTENT_URI,
                new String[] {"_id", "date", "msg_box", "read", "sub_id"},
                "m_type IN (128,132)",
                null,
                "date DESC")) {
      if (q != null)
        while (q.moveToNext() && rows.size() < 200) {
          long id = q.getLong(0);
          String peer = "未知号码";
          try (Cursor a =
              c.getContentResolver()
                  .query(
                      Uri.parse("content://mms/" + id + "/addr"),
                      new String[] {"address"},
                      "type=?",
                      new String[] {q.getInt(2) == 1 ? "137" : "151"},
                      null)) {
            if (a != null) {
              List<String> people = new ArrayList<>();
              while (a.moveToNext()) people.add(a.getString(0));
              if (!people.isEmpty()) peer = String.join(";", people);
            }
          }
          StringBuilder text = new StringBuilder();
          int files = 0;
          try (Cursor p =
              c.getContentResolver()
                  .query(
                      Uri.parse("content://mms/" + id + "/part"),
                      new String[] {"ct", "text"},
                      null,
                      null,
                      null)) {
            if (p != null)
              while (p.moveToNext()) {
                if (p.getString(0) != null && p.getString(0).startsWith("text/")) {
                  if (p.getString(1) != null) text.append(p.getString(1));
                } else if (!"application/smil".equals(p.getString(0))) files++;
              }
          }
          if (files > 0) text.append("\n[彩信附件 ").append(files).append("]");
          rows.add(
              new LocalPhonePresentation.Message(
                  "mms-" + id,
                  peer,
                  text.toString(),
                  q.getLong(1) * 1000,
                  q.getInt(2) == 1 ? 1 : 2,
                  q.getInt(3) != 0,
                  q.getInt(4),
                  "sent"));
        }
    }
    return rows;
  }

  private static void acknowledge(
      Context c, int sub, String location, byte[] transaction, boolean downloaded) {
    if (sub < 0 || transaction == null || transaction.length == 0) return;
    try {
      GenericPdu pdu =
          downloaded
              ? new AcknowledgeInd(PduHeaders.CURRENT_MMS_VERSION, transaction)
              : new NotifyRespInd(
                  PduHeaders.CURRENT_MMS_VERSION, transaction, PduHeaders.STATUS_DEFERRED);
      byte[] raw = new PduComposer(c, pdu).make();
      if (raw == null) return;
      String id = "mms-ack-" + UUID.randomUUID(), file = UUID.randomUUID() + ".pdu";
      Files.write(MMSFileProvider.file(c, file).toPath(), raw);
      JSONObject j = new JSONObject().put("file", file).put("state", "ack");
      if (!prefs(c).edit().putString(id, j.toString()).commit()) return;
      SmsManager manager = SmsManager.getSmsManagerForSubscriptionId(sub);
      android.os.Bundle config = null;
      try {
        config = manager.getCarrierConfigValues();
      } catch (RuntimeException ignored) {
      }
      String url =
          config != null && config.getBoolean(SmsManager.MMS_CONFIG_NOTIFY_WAP_MMSC_ENABLED)
              ? location
              : null;
      manager.sendMultimediaMessage(
          c, MMSFileProvider.uri(c, file), url, null, result(c, id, "ack"));
    } catch (Exception e) {
      BridgeLog.error("local_mms_protocol_response_failed", e);
    }
  }

  static void processingFailed(Context c, Intent intent) {
    if (intent == null || intent.getData() == null) return;
    String id = intent.getData().getLastPathSegment();
    try {
      JSONObject j = new JSONObject(prefs(c).getString(id, "{}"));
      if (!"received".equals(j.optString("state"))) {
        j.put("state", "failed");
        prefs(c).edit().putString(id, j.toString()).commit();
      }
    } catch (Exception ignored) {
    }
  }

  static SharedPreferences prefs(Context c) {
    return c.getSharedPreferences("local_mms", Context.MODE_PRIVATE);
  }
}
