package android.content;
public abstract class BroadcastReceiver {
    public abstract void onReceive(Context c, Intent i);
    public int getResultCode() { return "failed".equals(android.telephony.SmsManager.mode) ? 4 : -1; }
}
