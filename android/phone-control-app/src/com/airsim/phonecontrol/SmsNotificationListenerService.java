package com.airsim.phonecontrol;

import android.app.Notification;
import android.content.ComponentName;
import android.content.Context;
import android.net.Uri;
import android.os.Bundle;
import android.provider.Settings;
import android.service.notification.NotificationListenerService;
import android.service.notification.StatusBarNotification;

import org.json.JSONObject;

import java.time.Instant;
import java.util.UUID;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;

/**
 * MIUI does not reliably deliver SMS to a non-default app. With user-granted
 * notification access, forward only MIUI Messages notifications to the same
 * SMS event pipeline so replies appear on the iPhone. No other app is read.
 */
public final class SmsNotificationListenerService extends NotificationListenerService {
    private static final String MIUI_MESSAGES = "com.android.mms";
    private static final long NATIVE_GRACE_MS = 500;
    private static final ScheduledExecutorService FALLBACK = Executors.newSingleThreadScheduledExecutor();
    private static final SMSNotificationRecovery RECOVERY = new SMSNotificationRecovery();

    static boolean isEnabled(Context context) {
        String enabled = Settings.Secure.getString(context.getContentResolver(),
                "enabled_notification_listeners");
        if (enabled == null) return false;
        ComponentName component = new ComponentName(context, SmsNotificationListenerService.class);
        return enabled.contains(component.flattenToString())
                || enabled.contains(component.flattenToShortString());
    }

    @Override public void onNotificationPosted(StatusBarNotification sbn) {
        if (sbn == null || sbn.isOngoing() || !MIUI_MESSAGES.equals(sbn.getPackageName())) return;
        Notification notification = sbn.getNotification();
        if (notification == null || notification.extras == null) return;
        Bundle extras = notification.extras;
        String sender = text(extras.getCharSequence(Notification.EXTRA_TITLE));
        String body = SMSNotificationFallback.notificationBody(
                text(extras.getCharSequence(Notification.EXTRA_TEXT)),
                text(extras.getCharSequence(Notification.EXTRA_BIG_TEXT)));
        if (body.isEmpty()) return;
        if (!isActualMessageNotification(notification, sender, body)) return;
        Context application = getApplicationContext();
        long now = System.currentTimeMillis();
        long postedAt = sbn.getPostTime() > 0 ? sbn.getPostTime() : now;
        boolean redacted = SMSNotificationFallback.isRedactedBody(body);
        NotificationIdentity identity = messageIdentity(application, notification, body);
        long timestamp = SMSNotificationFallback.freshTimestamp(
                identity.timestamp(), notification.when, postedAt, now);
        if (redacted || timestamp == 0) {
            // Only the authorized inbox can establish the real content of a
            // placeholder or a fresh receipt for a delayed carrier message.
            RECOVERY.request(() -> {
                if (isEnabled(application)) SMSInboxScanner.scanAfterNotification(application);
            }, (task, delay) -> FALLBACK.schedule(task, delay, TimeUnit.MILLISECONDS));
            BridgeLog.info(redacted ? "sms_notification_redacted inbox_recovery_scheduled"
                    : "sms_notification_stale inbox_recovery_scheduled");
            return;
        }
        String address = SMSNotificationFallback.notificationSender(sender, identity.address());
        if (address.isEmpty()) return;
        String notificationKey = sbn.getKey();
        // A title-only notification can be a carrier name, and often has no
        // SIM. Give the PDU and authorised provider the first opportunity to
        // supply the canonical event before any cloud alert leaves the phone.
        FALLBACK.schedule(() -> {
            if (!isEnabled(application)) return;
            LocalSubscriptions.Incoming sim = LocalSubscriptions.incoming(application, extras);
            if (sim.slot().isEmpty() || SMSNotificationFallback.phoneNumber(address).isEmpty()) {
                SMSInboxScanner.scanAfterNotification(application);
            }
            forward(application, address, body, timestamp, postedAt, notificationKey, sim);
        }, NATIVE_GRACE_MS, TimeUnit.MILLISECONDS);
    }

    private static void forward(Context context, String address, String body, long timestamp,
                                long postedAt, String key, LocalSubscriptions.Incoming sim) {
        try {
            if (!isEnabled(context)) return;
            // Message timestamp + notification identity survives reposts. Do not suppress
            // every identical body for five minutes: it can be a second real SMS/SIM.
            String deliveryID = SMSDeliveryIdentity.id(StandaloneAgentStore.currentE2EKey(context),
                    "notification:" + key + "\0" + address + "\0" + sim.slot(), body, timestamp);
            JSONObject event = sim.event(UUID.randomUUID().toString(),
                    deliveryID, address, body, Instant.ofEpochMilli(timestamp).toString())
                    .put("sms_source", "notification").put("sms_received_at", postedAt);
            StandaloneAgentGateway.get(context).sendSMSEvent(event.toString());
            BridgeLog.info("sms_notification_received");
        } catch (Exception error) {
            BridgeLog.error("sms_notification_failed", error);
        }
    }

    private record NotificationIdentity(String address, long timestamp) {}

    private static NotificationIdentity messageIdentity(Context context, Notification notification, String body) {
        if (notification.extras.containsKey(Notification.EXTRA_MESSAGES)) {
            try {
                Notification.Style style = Notification.Builder.recoverBuilder(context, notification).getStyle();
                if (style instanceof Notification.MessagingStyle messages && !messages.getMessages().isEmpty()) {
                    var latest = messages.getMessages().get(messages.getMessages().size() - 1);
                    if (body.equals(SMSNotificationFallback.preview(text(latest.getText())))) {
                        String senderUri = latest.getSenderPerson() == null ? null : latest.getSenderPerson().getUri();
                        Uri uri = senderUri == null ? null : Uri.parse(senderUri);
                        String address = uri != null && "tel".equals(uri.getScheme()) ? text(uri.getSchemeSpecificPart()) : "";
                        return new NotificationIdentity(address, latest.getTimestamp());
                    }
                }
            } catch (RuntimeException ignored) { /* Preserve notification-only delivery. */ }
        }
        return new NotificationIdentity("", 0);
    }

    @Override public void onNotificationRemoved(StatusBarNotification sbn) {}

    private static boolean isActualMessageNotification(
            Notification notification, String sender, String body) {
        if (sender.contains("正在运行") || body.contains("点按即可了解详情或停止应用")) {
            return false;
        }
        String channel = notification.getChannelId();
        if (channel != null && channel.startsWith("Channel_Msg")) return true;
        return Notification.CATEGORY_MESSAGE.equals(notification.category);
    }

    private static String text(CharSequence value) {
        return value == null ? "" : value.toString().trim();
    }
}

