package android.telephony;
public record SubscriptionInfo(int id) {
    public int getSubscriptionId() { return id; }
    public int getSimSlotIndex() { return "moveLate".equals(SmsManager.mode) ? 3 : id-41; }
}
