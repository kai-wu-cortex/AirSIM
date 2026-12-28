package com.airsim.phonecontrol;

import android.content.Context;
import android.content.SharedPreferences;

import com.airsim.phonecontrol.SMSNotificationFallback.Line;

import org.json.JSONArray;
import org.json.JSONObject;

import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.HashSet;
import java.util.Set;

/** Durable SMS queue. Retain offline messages until delivered, or superseded by a local ACK. */
final class StandaloneSMSStore {
    private static final String FILE = "standalone_sms";
    private static final String RECORDS = "records";
    private static final String REVISION = "revision";
    private static final String RECEIPTS = "notification_receipts_v1";
    private static final String RECENT_IDS = "recent_delivery_ids";
    private static final int MAX_RECORDS = 512;
    private static final Object LOCK = new Object();
    private final SharedPreferences preferences;

    StandaloneSMSStore(Context context) {
        preferences = context.getApplicationContext().getSharedPreferences(FILE, Context.MODE_PRIVATE);
    }

    record Ingestion(boolean changed, boolean firstDelivery, JSONObject message) {}

    boolean add(JSONObject event, boolean cloudEnabled) throws Exception {
        return ingest(event, cloudEnabled, System.currentTimeMillis()).changed();
    }

    Ingestion ingest(JSONObject event, boolean cloudEnabled, long now) throws Exception {
        return ingest(event, cloudEnabled, now, "");
    }

    Ingestion ingest(JSONObject event, boolean cloudEnabled, long now, String deviceID) throws Exception {
        synchronized (LOCK) {
            String id = event.getString("delivery_id");
            String source = event.optString("sms_source");
            boolean nativeSMS = source.equals("native");
            boolean correlate = nativeSMS || source.equals("notification");
            Line line = line(event);
            long receivedAt = event.optLong("sms_received_at", 0);
            String address = event.optString("sms_address", event.optString("sender"));
            String content = event.optString("content");
            String fingerprint = correlate ? SMSNotificationFallback.fingerprint(address, content) : "";
            List<SMSNotificationFallback.Receipt> receipts = receipts(now);
            SMSNotificationFallback.Receipt linked = null;
            List<SMSNotificationFallback.Receipt> exact = new ArrayList<>();
            if (correlate) {
                for (var receipt : receipts) if (receipt.contains(id)) exact.add(receipt);
                // Legacy IDs omit the recipient. Never use a conflicting known
                // subscription or number, even if both observations say SIM 1.
                List<SMSNotificationFallback.Receipt> compatible = new ArrayList<>();
                for (var receipt : exact) if (line.compatible(receipt.line())) compatible.add(receipt);
                if (compatible.size() == 1) linked = compatible.get(0);
                else if (compatible.size() > 1) {
                    for (var receipt : compatible) if (line.equals(receipt.line())) {
                        if (linked != null) { linked = null; break; }
                        linked = receipt;
                    }
                } else {
                    linked = SMSNotificationFallback.match(receipts, nativeSMS, fingerprint,
                            receivedAt, line, address, content);
                }
            }
            SMSRecentDeliveryIDs recent = recentIDs();
            JSONArray records = records();
            // Upgrade a pre-ledger native row without changing its already delivered ID.
            boolean collision = linked == null && !exact.isEmpty();
            if (linked == null && nativeSMS && exact.stream().noneMatch(receipt -> receipt.canonicalID().equals(id))) {
                for (int i = 0; i < records.length(); i++) {
                    JSONObject old = records.getJSONObject(i);
                    if (!id.equals(old.optString("delivery_id"))) continue;
                    Line previous = line(old);
                    if (!line.compatible(previous)) collision = true;
                    else if (!collision || (!line.slot().isEmpty() && line.slot().equals(previous.slot()))) {
                        linked = new SMSNotificationFallback.Receipt(id, id, "", fingerprint, receivedAt, now, previous);
                    }
                    break;
                }
            }
            // A persisted random alias keeps conflicting SIMs separate without exposing
            // the slot in a reversible delivery-ID suffix to the Relay.
            String canonical = linked != null ? linked.canonicalID() : collision
                    ? "android-sms-" + java.util.UUID.randomUUID().toString().replace("-", "") : id;
            JSONObject existing = null;
            for (int i = 0; i < records.length(); i++) {
                if (canonical.equals(records.getJSONObject(i).optString("delivery_id"))) existing = records.getJSONObject(i);
            }
            boolean known = linked != null || existing != null || recent.contains(canonical) || (!collision && recent.contains(id));
            boolean changed = false;
            JSONObject record = existing;
            // A late native address or SIM correction reuses the original ID
            // locally, including after acknowledgement. Never alert again.
            Line resolved = linked == null ? line : linked.line().fillingFrom(line);
            // An acknowledged native SMS may no longer have a row. Do not
            // recreate it from a notification whose sender is a display alias.
            if (record == null && linked != null && !nativeSMS && !linked.nativeID().isEmpty())
                resolved = linked.line();
            boolean correction = linked != null && (!resolved.equals(linked.line())
                    || (nativeSMS && linked.nativeID().isEmpty()
                        && (!line.slot().isEmpty() || !fingerprint.equals(linked.fingerprint()))));
            if (!known || (record == null && correction)) {
                record = publicMessage(event).put("delivery_id", canonical)
                        .put("local_ack", false)
                        .put("cloud_sent", known || !cloudEnabled || RelayEgressGate.shared.isBlocked());
                if (receivedAt > 0) record.put("received_at_ms", receivedAt);
                if (!record.optBoolean("cloud_sent") && !deviceID.isEmpty()) record.put("cloud_device_id", deviceID);
                if (correction) {
                    record.put("sim_slot", resolved.slot());
                    if (resolved.subID() >= 0) record.put("sim_sub_id", resolved.subID());
                }
                records.put(record);
                changed = true;
            } else if (record != null && correlate) {
                changed = fillLine(record, event);
                if (nativeSMS && linked != null && !event.optString("sender").isBlank()
                        && !event.optString("sender").equals(record.optString("sender"))) {
                    record.put("sender", event.optString("sender"));
                    changed = true;
                }
                if (changed) record.put("local_ack", false);
            }
            if (correlate && !fingerprint.isEmpty() && receivedAt > 0
                    && receivedAt >= now - SMSNotificationFallback.RETAIN_MS && receivedAt <= now + 5_000) {
                if (linked != null) receipts.remove(linked);
                receipts.add(new SMSNotificationFallback.Receipt(canonical,
                        nativeSMS ? id : linked == null ? "" : linked.nativeID(),
                        nativeSMS ? linked == null ? "" : linked.notificationID() : id,
                        fingerprint, linked == null ? receivedAt : linked.receivedAt(), now,
                        resolved));
                while (receipts.size() > SMSNotificationFallback.MAX_RECENT) receipts.remove(0);
            }
            if (!id.equals(canonical)) recent.remember(id);
            while (records.length() > MAX_RECORDS) {
                recent.remember(records.getJSONObject(0).optString("delivery_id"));
                records.remove(0);
            }
            // Alias binding and queue mutation must survive or fail together.
            persist(records, recent, changed, receipts);
            JSONObject message = record == null ? publicMessage(event).put("delivery_id", canonical) : publicMessage(record);
            return new Ingestion(changed, !known, message);
        }
    }

    private List<SMSNotificationFallback.Receipt> receipts(long now) throws Exception {
        JSONArray values = new JSONArray(preferences.getString(RECEIPTS, "[]"));
        List<SMSNotificationFallback.Receipt> result = new ArrayList<>();
        for (int i = 0; i < values.length(); i++) {
            JSONObject value = values.getJSONObject(i);
            long saved = value.getLong("saved");
            if (saved < now - SMSNotificationFallback.RETAIN_MS || saved > now + 5_000) continue;
            result.add(new SMSNotificationFallback.Receipt(value.getString("canonical"),
                    value.optString("native"), value.optString("notification"), value.getString("fingerprint"),
                    value.getLong("received"), saved, new Line(value.optString("sim"),
                            value.optInt("sub_id", -1), value.optString("number_hash"))));
        }
        return result;
    }

    JSONArray localMessages() throws Exception {
        synchronized (LOCK) {
            JSONArray visible = new JSONArray();
            JSONArray records = records();
            for (int i = 0; i < records.length(); i++) {
                JSONObject record = records.getJSONObject(i);
                if (!record.optBoolean("local_ack")) visible.put(publicMessage(record));
            }
            return visible;
        }
    }

    // Old versions did not store the recipient. Capture the previous pairing
    // before it changes, never a push token or a key. An unknown owner stays local.
    void bindLegacyCloudRecipient(String previousDeviceID) throws Exception {
        synchronized (LOCK) {
            JSONArray records = records();
            boolean changed = false;
            for (int i = 0; i < records.length(); i++) {
                JSONObject row = records.getJSONObject(i);
                if (row.has("cloud_device_id") || row.optBoolean("cloud_sent") || row.optBoolean("cloud_rejected")) continue;
                row.put("cloud_device_id", previousDeviceID);
                changed = true;
            }
            if (changed) persist(records, recentIDs(), false);
        }
    }

    // The separate AVF forwarder uses the unscoped queue.
    JSONArray cloudPending() throws Exception {
        return cloudPending("", System.currentTimeMillis());
    }

    JSONArray cloudPending(String deviceID, long now) throws Exception {
        synchronized (LOCK) {
            JSONArray pending = new JSONArray();
            if (RelayEgressGate.shared.isBlocked()) return pending;
            JSONArray records = records();
            Set<String> superseded = new HashSet<>();
            for (int i = 0; i < records.length(); i++) {
                JSONObject record = records.getJSONObject(i);
                if (record.optBoolean("cloud_sent") || record.optBoolean("cloud_rejected")) continue;
                if (!deviceID.equals(record.optString("cloud_device_id", deviceID))) continue;
                // Keep the normal local/APNs race. Once the iPhone has ACKed an
                // old item, a later network recovery must not alert for it again.
                if (record.optBoolean("local_ack") && receiptTime(record) < now - SMSNotificationFallback.NOTIFICATION_WINDOW_MS) {
                    superseded.add(record.getString("delivery_id"));
                    continue;
                }
                pending.put(publicMessage(record));
            }
            if (!superseded.isEmpty()) mutate(superseded, "cloud_sent");
            return pending;
        }
    }

    private static long receiptTime(JSONObject record) {
        long receipt = record.optLong("received_at_ms", 0);
        if (receipt > 0) return receipt;
        try { return Instant.parse(record.optString("timestamp")).toEpochMilli(); }
        catch (RuntimeException invalid) { return 0; }
    }

    void acknowledge(JSONArray ids) throws Exception {
        synchronized (LOCK) {
            Set<String> accepted = new HashSet<>();
            for (int i = 0; i < ids.length(); i++) accepted.add(ids.optString(i));
            mutate(accepted, "local_ack");
        }
    }

    void markCloudSent(String id) throws Exception {
        synchronized (LOCK) {
            mutate(Set.of(id), "cloud_sent");
        }
    }

    /** Remove only the cloud delivery obligation; keep unread local messages and dedup IDs. */
    void discardCloudBacklog() throws Exception {
        synchronized (LOCK) {
            Set<String> all = new HashSet<>();
            JSONArray records = records();
            for (int index = 0; index < records.length(); index++) {
                all.add(records.getJSONObject(index).optString("delivery_id"));
            }
            mutate(all, "cloud_sent");
        }
    }

    void markCloudRejected(String id) throws Exception {
        synchronized (LOCK) { mutate(Set.of(id), "cloud_rejected"); }
    }

    int pendingCount() throws Exception { return localMessages().length(); }
    long revision() { synchronized (LOCK) { return preferences.getLong(REVISION, 0); } }

    private void mutate(Set<String> ids, String flag) throws Exception {
        JSONArray source = records();
        JSONArray updated = new JSONArray();
        SMSRecentDeliveryIDs recent = recentIDs();
        boolean changed = false;
        for (int i = 0; i < source.length(); i++) {
            JSONObject record = source.getJSONObject(i);
            if (ids.contains(record.optString("delivery_id")) && !record.optBoolean(flag)) {
                record.put(flag, true);
                changed = true;
            }
            if (!record.optBoolean("local_ack")
                    || (!record.optBoolean("cloud_sent") && !record.optBoolean("cloud_rejected"))) updated.put(record);
            else recent.remember(record.optString("delivery_id"));
        }
        if (changed) persist(updated, recent, "local_ack".equals(flag));
    }

    private JSONArray records() throws Exception {
        return new JSONArray(preferences.getString(RECORDS, "[]"));
    }

    private SMSRecentDeliveryIDs recentIDs() throws Exception {
        JSONArray encoded = new JSONArray(preferences.getString(RECENT_IDS, "[]"));
        java.util.ArrayList<String> values = new java.util.ArrayList<>();
        for (int index = 0; index < encoded.length(); index++) values.add(encoded.optString(index));
        return new SMSRecentDeliveryIDs(values);
    }

    private static int subscription(JSONObject event) {
        Object value = event.opt("sim_sub_id");
        if (!(value instanceof Integer || value instanceof Long)) return -1;
        long id = ((Number) value).longValue();
        return id >= 0 && id < Integer.MAX_VALUE ? (int) id : -1;
    }

    private static Line line(JSONObject event) throws Exception {
        String number = SMSNotificationFallback.lineNumberKey(event.optString("sim_number"));
        return new Line(SMSNotificationFallback.slot(event.optString("sim_slot")), subscription(event),
                SMSNotificationFallback.fingerprint("sim", number));
    }

    // Snapshot the receiving line only. Never consult today's default SIM
    // while replaying an old row or replace verified data with a sparse retry.
    private static boolean fillLine(JSONObject target, JSONObject source) throws Exception {
        boolean changed = false;
        String slot = SMSNotificationFallback.slot(source.optString("sim_slot"));
        if (!slot.isEmpty() && SMSNotificationFallback.slot(target.optString("sim_slot")).isEmpty()) {
            target.put("sim_slot", slot);
            changed = true;
        }
        if (subscription(source) >= 0 && subscription(target) < 0) {
            target.put("sim_sub_id", subscription(source));
            changed = true;
        }
        for (String key : List.of("sim_number", "sim_carrier")) {
            String value = source.optString(key).trim();
            if (!source.isNull(key) && !value.isEmpty() && target.optString(key).isBlank()) {
                target.put(key, value);
                changed = true;
            }
        }
        return changed;
    }

    private JSONObject publicMessage(JSONObject record) throws Exception {
        JSONObject message = new JSONObject().put("delivery_id", record.getString("delivery_id"))
                .put("sender", record.optString("sender"))
                .put("content", record.optString("content"))
                .put("sim_slot", record.optString("sim_slot"))
                .put("timestamp", record.optString("timestamp"));
        fillLine(message, record);
        long receipt = record.optLong("received_at_ms", 0);
        if (receipt > 0) message.put("received_at_ms", receipt);
        return message;
    }

    private void persist(JSONArray records, SMSRecentDeliveryIDs recent, boolean advanceRevision) throws Exception {
        persist(records, recent, advanceRevision, null);
    }

    private void persist(JSONArray records, SMSRecentDeliveryIDs recent, boolean advanceRevision,
                         List<SMSNotificationFallback.Receipt> receipts) throws Exception {
        JSONArray tombstones = new JSONArray();
        for (String id : recent.snapshot()) tombstones.put(id);
        SharedPreferences.Editor editor = preferences.edit().putString(RECORDS, records.toString())
                .putString(RECENT_IDS, tombstones.toString());
        if (receipts != null) {
            JSONArray values = new JSONArray();
            for (var receipt : receipts) values.put(new JSONObject()
                    .put("canonical", receipt.canonicalID()).put("native", receipt.nativeID())
                    .put("notification", receipt.notificationID()).put("fingerprint", receipt.fingerprint())
                    .put("received", receipt.receivedAt()).put("saved", receipt.savedAt())
                    .put("sim", receipt.line().slot()).put("sub_id", receipt.line().subID())
                    .put("number_hash", receipt.line().numberHash()));
            editor.putString(RECEIPTS, values.toString());
        }
        if (advanceRevision) editor.putLong(REVISION, revision() + 1);
        if (!editor.commit()) throw new IllegalStateException("无法保存接收短信");
    }
}
