package com.airsim.phonecontrol;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.List;
import java.util.regex.Pattern;

/** Conservative, one-to-one correlation. The store persists receipts atomically with SMS. */
final class SMSNotificationFallback {
    static final long MATCH_MS = 5_000;
    static final long RETAIN_MS = 24 * 60 * 60 * 1_000L;
    static final int MAX_RECENT = 512;
    static final long NOTIFICATION_WINDOW_MS = 15 * 60 * 1_000L;
    private static final Pattern NUMBER = Pattern.compile("\\+?[0-9 ().-]+");

    // MIUI decorates its notification preview with the unread total. This
    // is never applied to a broadcast PDU or an inbox row.
    private static final Pattern UNREAD_COUNT = Pattern.compile(
            "^[\\[［]\\s*[1-9][0-9]{0,5}\\s*[条條]\\s*[\\]］]\\s*");

    // Keep only a digest of the receiving number in the receipt ledger after
    // an ACK. Carrier names aren't stable or unique enough for correlation.
    record Line(String slot, int subID, String numberHash) {
        boolean compatible(Line other) {
            return (slot.isEmpty() || other.slot.isEmpty() || slot.equals(other.slot))
                    && (subID < 0 || other.subID < 0 || subID == other.subID)
                    && (numberHash.isEmpty() || other.numberHash.isEmpty() || numberHash.equals(other.numberHash));
        }

        Line fillingFrom(Line other) {
            return new Line(slot.isEmpty() ? other.slot : slot, subID < 0 ? other.subID : subID,
                    numberHash.isEmpty() ? other.numberHash : numberHash);
        }
    }

    record Receipt(String canonicalID, String nativeID, String notificationID,
                   String fingerprint, long receivedAt, long savedAt, Line line) {
        Receipt(String canonicalID, String nativeID, String notificationID, String fingerprint,
                long receivedAt, long savedAt, String simSlot) {
            this(canonicalID, nativeID, notificationID, fingerprint, receivedAt, savedAt, new Line(simSlot, -1, ""));
        }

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

    // Some carrier/MIUI messages contain NUL padding after the text. Do not
    // trim whitespace, punctuation or embedded characters from a real SMS.
    static String unpad(String value) {
        int end = value.length();
        while (end > 0 && value.charAt(end - 1) == '\0') end--;
        return value.substring(0, end);
    }

    static String preview(String text) {
        return text == null ? "" : UNREAD_COUNT.matcher(text.trim()).replaceFirst("");
    }

    static String notificationBody(String text, String expanded) {
        String body = preview(text);
        String big = preview(expanded);
        if (!big.isEmpty() && !isRedactedBody(big)
                && (body.isEmpty() || isRedactedBody(body) || big.startsWith(body))) return big;
        return body;
    }

    // MIUI may repost an unread SMS with a new post time. Prefer the matching
    // message date, then the original notification date. A stale notification
    // can trigger an authorized inbox scan, but cannot create a fresh SMS.
    static long freshTimestamp(long messageAt, long when, long postedAt, long now) {
        long timestamp = messageAt > 0 ? messageAt : when > 0 ? when : postedAt;
        return timestamp >= now - NOTIFICATION_WINDOW_MS ? timestamp : 0;
    }

    static String phoneNumber(String value) {
        String text = value == null ? "" : value.trim();
        if (!NUMBER.matcher(text).matches()) return "";
        String digits = text.replaceAll("[ ().-]", "");
        return digits.isEmpty() || digits.equals("+") ? "" : digits;
    }

    static String lineNumberKey(String value) {
        String digits = phoneNumber(value);
        // Compare the entire subscriber number, never a masked value or last four digits.
        if (digits.matches("(?:\\+86|0086|86)1[3-9][0-9]{9}")) return digits.substring(digits.length() - 11);
        return digits.matches("[+]?[0-9]{7,20}") ? digits : "";
    }

    static String notificationSender(String title, String telAddress) {
        String number = phoneNumber(telAddress);
        return number.isEmpty() ? title : number;
    }

    static String fingerprint(String sender, String body) throws Exception {
        String value = sender == null ? "" : sender.trim();
        if (value.isEmpty() || body == null || body.isBlank()) return "";
        String number = phoneNumber(value);
        if (!number.isEmpty()) value = number;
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
                         long receivedAt, String simSlot) throws Exception {
        return match(receipts, nativeSMS, fingerprint, receivedAt, new Line(simSlot, -1, ""), "", "");
    }

    // These are matching candidates only. A carrier's display name cannot by
    // itself supply a reply address. Require a real native observation with
    // identical content, compatible slot and a unique match within MATCH_MS.
    private static List<String> carrierAliases(boolean nativeSMS, String sender) {
        if (nativeSMS) return switch (phoneNumber(sender)) {
            case "10000", "10001" -> List.of("中国电信");
            case "10086" -> List.of("中国移动");
            case "10010" -> List.of("中国联通");
            default -> List.of();
        };
        return switch (sender) {
            case "中国电信" -> List.of("10000", "10001");
            case "中国移动" -> List.of("10086");
            case "中国联通" -> List.of("10010");
            default -> List.of();
        };
    }

    static Receipt match(List<Receipt> receipts, boolean nativeSMS, String fingerprint,
                         long receivedAt, Line line, String sender, String content) throws Exception {
        if (fingerprint.isEmpty() || receivedAt <= 0) return null;
        List<String> candidates = new ArrayList<>();
        candidates.add(fingerprint);
        for (String alias : carrierAliases(nativeSMS, sender.trim())) {
            candidates.add(fingerprint(alias, content));
        }
        // Carrier preview times may be rounded to whole seconds.
        long window = MATCH_MS + (candidates.size() > 1 ? 1_000 : 0);
        Receipt candidate = null;
        for (Receipt receipt : receipts) {
            if (nativeSMS ? !receipt.nativeID().isEmpty() : !receipt.notificationID().isEmpty()) continue;
            if (!candidates.contains(receipt.fingerprint())
                    || receipt.receivedAt() < receivedAt - window
                    || receipt.receivedAt() > receivedAt + window) continue;
            if (!line.compatible(receipt.line())) continue;
            // Never guess which SIM/message owns a notification when more than one fits.
            if (candidate != null) return null;
            candidate = receipt;
        }
        return candidate;
    }
}
