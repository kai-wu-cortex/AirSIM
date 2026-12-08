package com.airsim.phonecontrol;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.List;
import java.util.regex.Pattern;

/** Conservative, one-to-one correlation. The store persists receipts atomically with SMS. */
final class SMSNotificationFallback {
    static final long MATCH_MS = 5_000;
    static final long RETAIN_MS = 24 * 60 * 60 * 1_000L;
    static final int MAX_RECENT = 512;
    private static final Pattern NUMBER = Pattern.compile("\\+?[0-9 ().-]+");

    record Receipt(String canonicalID, String nativeID, String notificationID,
                   String fingerprint, long receivedAt, long savedAt, String simSlot) {
        boolean contains(String id) { return id.equals(nativeID) || id.equals(notificationID); }
    }

    // Exact system placeholders only. Never redact a real SMS just because it
    // mentions sensitive information, passwords, a bank, or a verification code.
    static boolean isRedactedBody(String value) {
        if (value == null) return false;
        String text = value.trim().replaceAll("[。.!！]+$", "").toLowerCase(java.util.Locale.ROOT);
        return switch (text) {
            case "收到敏感短信", "收到一条敏感短信", "你收到一条敏感短信", "您收到一条敏感短信",
                 "您收到了一条敏感短信", "你收到了一条敏感短信", "敏感通知内容已隐藏",
                 "敏感通知内容已被隐藏", "敏感内容已隐藏", "sensitive notification content hidden" -> true;
            default -> false;
        };
    }

    static String notificationBody(String text, String expanded) {
        String body = text == null ? "" : text.trim();
        String big = expanded == null ? "" : expanded.trim();
        if (!big.isEmpty() && !isRedactedBody(big)
                && (body.isEmpty() || isRedactedBody(body) || big.startsWith(body))) return big;
        return body;
    }

    static String fingerprint(String sender, String body) throws Exception {
        String value = sender == null ? "" : sender.trim();
        if (value.isEmpty() || body == null || body.isBlank()) return "";
        if (NUMBER.matcher(value).matches()) value = value.replaceAll("[ ().-]", "");
        byte[] digest = MessageDigest.getInstance("SHA-256").digest(
                (value + "\0" + body.trim()).getBytes(StandardCharsets.UTF_8));
        StringBuilder result = new StringBuilder();
        for (byte b : digest) result.append(String.format(java.util.Locale.ROOT, "%02x", b & 255));
        return result.toString();
    }

    static String slot(String value) {
        return value != null && value.matches("SIM [1-9][0-9]?") ? value : "";
    }

    static Receipt match(List<Receipt> receipts, boolean nativeSMS, String fingerprint,
                         long receivedAt, String simSlot) {
        if (fingerprint.isEmpty() || receivedAt <= 0) return null;
        Receipt candidate = null;
        for (Receipt receipt : receipts) {
            if (nativeSMS ? !receipt.nativeID().isEmpty() : !receipt.notificationID().isEmpty()) continue;
            if (!receipt.fingerprint().equals(fingerprint)
                    || receipt.receivedAt() < receivedAt - MATCH_MS
                    || receipt.receivedAt() > receivedAt + MATCH_MS) continue;
            if (!simSlot.isEmpty() && !receipt.simSlot().isEmpty() && !simSlot.equals(receipt.simSlot())) continue;
            // Never guess which SIM/message owns a notification when more than one fits.
            if (candidate != null) return null;
            candidate = receipt;
        }
        return candidate;
    }
}
