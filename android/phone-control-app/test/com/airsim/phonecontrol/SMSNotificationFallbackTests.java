package com.airsim.phonecontrol;

public final class SMSNotificationFallbackTests {
    private static final long POSTED = 100_000;
    private static final long FORWARD = POSTED + SMSNotificationFallback.WAIT_MS;

    public static void main(String[] args) {
        SMSNotificationFallback fallback = new SMSNotificationFallback();
        check(!fallback.consumeMatch("123", "Test", POSTED, FORWARD), "notification-only SMS still forwards");

        fallback.record("one", "+85212345678", "Test", POSTED - 500, POSTED);
        check(fallback.consumeMatch("+852 1234 5678", "Test", POSTED, FORWARD), "broadcast before notification");
        fallback.record("one", "+85212345678", "Test", POSTED - 500, FORWARD);
        check(!fallback.consumeMatch("+85212345678", "Test", POSTED, FORWARD), "inbox retry cannot match twice");

        fallback.record("two", "123", "Test", POSTED + 500, POSTED + 500);
        check(!fallback.consumeMatch("456", "Test", POSTED, FORWARD), "different sender");
        check(!fallback.consumeMatch("123", "Other", POSTED, FORWARD), "different message body");
        check(fallback.consumeMatch("123", "Test", POSTED, FORWARD), "broadcast after notification");

        fallback.record("three", "123", "Test", POSTED + 600, POSTED + 600);
        check(fallback.consumeMatch("123", "Test", POSTED + 600, FORWARD), "separate native delivery can match");

        fallback.record("old", "123", "Test", POSTED - 6_000, POSTED);
        check(!fallback.consumeMatch("123", "Test", POSTED, FORWARD), "old inbox scan cannot suppress a new SMS");
        fallback.record("stale", "123", "Test", POSTED, POSTED);
        check(!fallback.consumeMatch("123", "Test", POSTED + 5_001, POSTED + 7_001), "expired receipt");
        System.out.println("SMSNotificationFallbackTests passed");
    }

    private static void check(boolean condition, String description) {
        if (!condition) throw new AssertionError(description);
    }
}
