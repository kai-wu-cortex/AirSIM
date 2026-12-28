package com.airsim.phonecontrol;
import java.util.List;
public final class SMSNotificationFallbackTests {
    private static int checks;
    public static void main(String[] args) throws Exception {
        repostedNotifications();
        String fp = SMSNotificationFallback.fingerprint("+852 1234 5678", " Test ");
        check(fp.equals(SMSNotificationFallback.fingerprint("+85212345678", "Test")), "format normalization");
        var receipt = new SMSNotificationFallback.Receipt("a", "a", "", fp, 100000, 100000, "SIM 1");
        check(SMSNotificationFallback.match(List.of(receipt), false, fp, 100500, "") == receipt, "native first");
        check(SMSNotificationFallback.match(List.of(receipt), true, fp, 100500, "") == null, "never collapse two native SMS");
        check(SMSNotificationFallback.match(List.of(receipt), false, fp, 100500, "SIM 2") == null, "different SIM");
        check(SMSNotificationFallback.match(List.of(receipt), false, fp, 105001, "") == null, "different arrival time");
        check(SMSNotificationFallback.match(List.of(receipt), false, "different", 100500, "") == null, "different content");
        var other = new SMSNotificationFallback.Receipt("b", "b", "", fp, 100500, 100500, "SIM 2");
        check(SMSNotificationFallback.match(List.of(receipt, other), false, fp, 100500, "") == null, "ambiguous dual SIM");
        check(SMSNotificationFallback.match(List.of(receipt, other), false, fp, 100500, "SIM 2") == other, "explicit SIM resolves ambiguity");
        for (String body : List.of("收到敏感短信", "您收到了一条敏感短信。", "敏感通知内容已隐藏", "Sensitive notification content hidden")) {
            check(SMSNotificationFallback.isRedactedBody(body), "system placeholder");
        }
        for (String body : List.of("验证码 123456", "【银行】敏感信息请勿泄露", "朋友说收到敏感短信，怎么办？", "您的短信验证码为 000000")) {
            check(!SMSNotificationFallback.isRedactedBody(body), "actual body must remain visible");
        }
        check(SMSNotificationFallback.notificationBody("预览", "预览完整正文").equals("预览完整正文"), "expanded content");
        check(SMSNotificationFallback.notificationBody("收到敏感短信", "验证码 123456").equals("验证码 123456"), "available full body");
        check(SMSNotificationFallback.notificationBody("验证码 123456", "收到敏感短信").equals("验证码 123456"), "placeholder cannot replace actual body");
        check(SMSNotificationFallback.notificationBody("消息 A", "消息 B").equals("消息 A"), "unrelated expanded text not guessed");
        check(SMSNotificationFallback.notificationBody(null, "完整正文").equals("完整正文"), "expanded-only body");
        check(SMSNotificationFallback.notificationBody("[6条]小知还在成长中。。", null)
                .equals("小知还在成长中。。"), "MIUI count is not part of the message");
        check(SMSNotificationFallback.notificationBody("［ 3 條 ］ 账单", "账单通知")
                .equals("账单通知"), "expanded text matches after removing the count");
        check(SMSNotificationFallback.notificationBody("[5条]收到敏感短信", "验证码 123456")
                .equals("验证码 123456"), "count does not hide redaction");
        check(SMSNotificationFallback.isRedactedBody(SMSNotificationFallback.preview("[8条]收到敏感短信。")),
                "counted privacy placeholders still trigger inbox recovery");
        check(SMSNotificationFallback.preview("【中国电信】余额 [4条]").equals("【中国电信】余额 [4条]"),
                "keep sender signatures and inner brackets");
        check(SMSNotificationFallback.preview("[123456]是您的验证码").equals("[123456]是您的验证码"),
                "keep numeric brackets in actual content");
        check(SMSNotificationFallback.unpad(" [4条] A\0B。。 \0\0").equals(" [4条] A\0B。。 "),
                "native messages lose only trailing NUL padding");
        check(SMSNotificationFallback.notificationSender("中国电信", "10000").equals("10000"),
                "trusted tel address wins over MIUI title");
        check(SMSNotificationFallback.notificationSender("Alice", "+852 1234 5678").equals("+85212345678"),
                "normalize structured phone data");
        check(SMSNotificationFallback.notificationSender("中国电信", "").equals("中国电信"),
                "do not guess 10000 from a label alone");
        check(SMSNotificationFallback.notificationSender("Alice", "Bob 123").equals("Alice"),
                "not a phone number");
        System.out.println("SMSNotificationFallbackTests passed: " + checks + " checks");
    }

    private static void repostedNotifications() {
        long now = 1_800_000_000_000L;
        long old = now - 24L * 60 * 60 * 1_000;
        long recent = now - 2_000;
        long cutoff = now - 15L * 60 * 1_000;
        check(SMSNotificationFallback.freshTimestamp(old, now, now, now) == 0,
                "old matching MessagingStyle message survives a fresh notification post only in the inbox");
        check(SMSNotificationFallback.freshTimestamp(0, old, now, now) == 0,
                "MIUI repost cannot refresh the original notification date");
        check(SMSNotificationFallback.freshTimestamp(0, 0, old, now) == 0,
                "a delayed callback cannot refresh an old post");
        check(SMSNotificationFallback.freshTimestamp(recent, old, now, now) == recent,
                "a new matching message wins over a stale conversation date");
        check(SMSNotificationFallback.freshTimestamp(0, recent, now, now) == recent
                        && SMSNotificationFallback.freshTimestamp(0, recent, now + 500, now + 500) == recent,
                "MIUI repost within the window retains the same identity");
        check(SMSNotificationFallback.freshTimestamp(0, 0, recent, now) == recent,
                "fresh notification-only SMS with no message date uses post time");
        check(SMSNotificationFallback.freshTimestamp(0, cutoff, now, now) == cutoff
                        && SMSNotificationFallback.freshTimestamp(0, cutoff - 1, now, now) == 0,
                "notification window includes the 15 minute boundary");
    }
    private static void check(boolean ok, String label) { checks++; if (!ok) throw new AssertionError(label); }
}
