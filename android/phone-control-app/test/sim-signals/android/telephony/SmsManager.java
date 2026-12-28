package android.telephony;
public final class SmsManager {
    public static int defaultID = 10;
    public static boolean denied;
    public static int getDefaultSmsSubscriptionId() {
        if (denied) throw new SecurityException("unavailable");
        return defaultID;
    }
}
