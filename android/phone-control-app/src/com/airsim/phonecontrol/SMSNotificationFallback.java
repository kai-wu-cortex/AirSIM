package com.airsim.phonecontrol;

import java.util.ArrayDeque;
import java.util.regex.Pattern;

/** Correlates an OEM notification with a recently queued Android inbox event. */
final class SMSNotificationFallback {
    static final long WAIT_MS = 2_000;
    private static final long MATCH_MS = 5_000;
    private static final int MAX_RECENT = 64;
    private static final Pattern FORMATTED_NUMBER = Pattern.compile("\\+?[0-9 ().-]+");
    static final SMSNotificationFallback INSTANCE = new SMSNotificationFallback();

    private final ArrayDeque<Receipt> recent = new ArrayDeque<>();

    synchronized void record(String deliveryID, String sender, String body, long receivedAt, long now) {
        discardExpired(now);
        if (receivedAt < now - MATCH_MS || receivedAt > now || sender == null || sender.isBlank()) return;
        for (Receipt receipt : recent) {
            if (receipt.deliveryID.equals(deliveryID)) return;
        }
        if (recent.size() == MAX_RECENT) recent.removeFirst();
        recent.addLast(new Receipt(deliveryID, senderKey(sender), body.trim(), receivedAt));
    }

    synchronized boolean consumeMatch(String sender, String body, long postedAt, long now) {
        discardExpired(now);
        String senderKey = senderKey(sender);
        Receipt closest = null;
        long bestDistance = MATCH_MS + 1;
        for (Receipt receipt : recent) {
            if (receipt.matched || !receipt.sender.equals(senderKey) || !receipt.body.equals(body)) continue;
            long distance = Math.abs(receipt.receivedAt - postedAt);
            if (distance < bestDistance) {
                closest = receipt;
                bestDistance = distance;
            }
        }
        if (closest == null) return false;
        closest.matched = true;
        return true;
    }

    private static String senderKey(String sender) {
        String value = sender.trim();
        return FORMATTED_NUMBER.matcher(value).matches() ? value.replaceAll("[ ().-]", "") : value;
    }

    private void discardExpired(long now) {
        recent.removeIf(receipt -> receipt.receivedAt < now - MATCH_MS - WAIT_MS
                || receipt.receivedAt > now);
    }

    private static final class Receipt {
        final String deliveryID;
        final String sender;
        final String body;
        final long receivedAt;
        boolean matched;

        Receipt(String deliveryID, String sender, String body, long receivedAt) {
            this.deliveryID = deliveryID;
            this.sender = sender;
            this.body = body;
            this.receivedAt = receivedAt;
        }
    }
}
