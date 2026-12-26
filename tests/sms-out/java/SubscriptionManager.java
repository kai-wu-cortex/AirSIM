package android.telephony;
public class SubscriptionManager {
    public static int getDefaultSmsSubscriptionId() { return 999; }
    public SubscriptionInfo getActiveSubscriptionInfo(int id) { return new SubscriptionInfo(id); }
}
