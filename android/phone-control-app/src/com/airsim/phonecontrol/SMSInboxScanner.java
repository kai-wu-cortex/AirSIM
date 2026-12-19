package com.airsim.phonecontrol;

import android.Manifest;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.provider.BaseColumns;
import android.provider.Telephony;

import org.json.JSONArray;
import org.json.JSONObject;

import java.time.Instant;
import java.util.UUID;

/** Optional READ_SMS fallback with a short first-scan recovery window. */
final class SMSInboxScanner {
    private static final String PREFS = "sms_inbox_fallback";
    private static final String LAST_ID = "last_inbox_id";
    private static final String SCANNER_VERSION = "scanner_version";
    private static final int CURRENT_SCANNER_VERSION = 3;
    private static final long INTERVAL_MS = 30_000;
    private static final int BATCH_SIZE = 100;
    private static long lastScanTime;

    private SMSInboxScanner() {}

    static synchronized void scanIfDue(Context context) {
        if (context.checkSelfPermission(Manifest.permission.READ_SMS)
                != PackageManager.PERMISSION_GRANTED) return;
        long now = System.currentTimeMillis();
        if (now >= lastScanTime && now - lastScanTime < INTERVAL_MS) return;
        scanAfterNotification(context);
    }

    /** Notification retries bypass the polling interval, but never bypass READ_SMS consent. */
    static synchronized void scanAfterNotification(Context context) {
        if (context.checkSelfPermission(Manifest.permission.READ_SMS)
                != PackageManager.PERMISSION_GRANTED) return;
        lastScanTime = System.currentTimeMillis();
        try {
            scan(context.getApplicationContext());
        } catch (Exception error) {
            BridgeLog.error("sms_inbox_scan_failed", error);
        }
    }

    private static void scan(Context context) throws Exception {
        SharedPreferences preferences = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        if (preferences.getInt(SCANNER_VERSION, 0) < CURRENT_SCANNER_VERSION) {
            // One-time migration: older builds skipped the whole inbox on first
            // scan, dropping messages received while AirSIM was stopped.
            preferences.edit().remove(LAST_ID)
                    .putInt(SCANNER_VERSION, CURRENT_SCANNER_VERSION).commit();
        }
        long now = System.currentTimeMillis();
        // MIUI can hide rows from the app. Prefer the complete shell view.
        SMSInboxCatchUp shell = new SMSInboxCatchUp(preferences, true, now);
        String privileged = ShizukuBridgeManager.get(context).recentSms(
                shell.afterID(), shell.cutoff(), BATCH_SIZE);
        if (privileged != null && privileged.startsWith("[")) {
            try {
                JSONArray rows = new JSONArray(privileged);
                int queued = 0;
                for (int index = 0; index < rows.length(); index++) {
                    JSONObject row = rows.getJSONObject(index);
                    long sentAt = row.optLong("date_sent", 0);
                    if (shell.process(row.optLong("id", -1), row.optLong("date", 0), sentAt,
                            arrival -> queueIncoming(context, row.optString("address", ""),
                                    row.optString("body", ""), sentAt, arrival, row.optInt("sub_id", -1)))) {
                        queued++;
                    }
                }
                finish(shell, "shizuku", rows.length(), queued);
                return;
            } catch (Exception error) {
                BridgeLog.error("sms_inbox_privileged_scan_failed", error);
            }
        }

        SMSInboxCatchUp local = new SMSInboxCatchUp(preferences, false, now);
        boolean firstScan = local.afterID() < 0;
        String cutoff = Long.toString(local.cutoff());
        String[] projection = {BaseColumns._ID, Telephony.Sms.ADDRESS, Telephony.Sms.BODY,
                Telephony.Sms.DATE, Telephony.Sms.DATE_SENT, "sub_id"};
        String selection = firstScan
                ? "(date >= ? OR ((date IS NULL OR date <= 0) AND date_sent >= ?))" : BaseColumns._ID + " > ?";
        String[] args = firstScan ? new String[]{cutoff, cutoff} : new String[]{Long.toString(local.afterID())};
        try (Cursor cursor = context.getContentResolver().query(Telephony.Sms.Inbox.CONTENT_URI,
                projection, selection, args, BaseColumns._ID + " ASC")) {
            if (cursor == null) throw new IllegalStateException("SMS inbox provider unavailable");
            int scanned = 0;
            int queued = 0;
            while (scanned < BATCH_SIZE && cursor.moveToNext()) {
                scanned++;
                long sentAt = cursor.getLong(4);
                if (local.process(cursor.getLong(0), cursor.getLong(3), sentAt,
                        arrival -> queueIncoming(context, cursor.getString(1), cursor.getString(2),
                                sentAt, arrival, cursor.isNull(5) ? -1 : cursor.getInt(5)))) {
                    queued++;
                }
            }
            finish(local, "provider", scanned, queued);
        }
    }

    private static void finish(SMSInboxCatchUp scan, String source, int rows, int queued) {
        scan.finishPage(rows, BATCH_SIZE);
        if (rows > 0) BridgeLog.info("sms_inbox_scan source=" + source + " rows=" + rows
                + " recent=" + queued + " skipped=" + (rows - queued)
                + " catch_up_complete=" + (rows < BATCH_SIZE));
    }

    private static boolean queueIncoming(
            Context context, String sender, String content, long sentAt,
            long receivedAt, int subscriptionID) throws Exception {
        if (content == null) return false;
        content = SMSNotificationFallback.unpad(content);
        if (content.isEmpty()) return false;
        // The original carrier time still identifies the matching SMS broadcast.
        long timestamp = SMSDeliveryIdentity.providerTimestamp(sentAt, receivedAt);
        String deliveryID = SMSDeliveryIdentity.id(StandaloneAgentStore.currentE2EKey(context), sender, content, timestamp);
        JSONObject event = new JSONObject(WireJson.smsEvent(UUID.randomUUID().toString(),
                deliveryID, sender == null ? "" : sender, content,
                Instant.ofEpochMilli(timestamp).toString(), LocalSubscriptions.incomingSMSSlot(subscriptionID)));
        if (RuntimeMode.isStandalone(context)) {
            event.put("sms_source", "native").put("sms_received_at", receivedAt);
            StandaloneAgentGateway.get(context).sendSMSEvent(event.toString());
        } else {
            new StandaloneSMSStore(context).add(event, true);
        }
        return true;
    }
}
