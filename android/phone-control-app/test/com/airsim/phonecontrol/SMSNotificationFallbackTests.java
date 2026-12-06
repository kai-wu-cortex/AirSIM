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
        System.out.println("SMSNotificationFallbackTests passed: 8 checks");
    }
    private static void check(boolean ok, String label) { if (!ok) throw new AssertionError(label); }
}
