package com.airsim.phonecontrol;
import java.util.List;
public final class SMSNotificationFallbackTests {
    public static void main(String[] args) throws Exception {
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
        System.out.println("SMSNotificationFallbackTests passed: 21 checks");
    }
    private static void check(boolean ok, String label) { if (!ok) throw new AssertionError(label); }
}
