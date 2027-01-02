package android.telephony;
import android.app.PendingIntent;
import java.util.ArrayList;
public class SmsManager {
    public static int segments = 1;
    public static int submissions, sentSubscription, result = -1;
    private int subscription;
    public static SmsManager getSmsManagerForSubscriptionId(int id) {
        SmsManager manager = new SmsManager();
        manager.subscription = id;
        return manager;
    }
    public void sendTextMessage(String number, String center, String body, PendingIntent sent, PendingIntent delivery) {
        submissions++;
        sentSubscription = subscription;
        sent.deliver(result);
    }
    public void sendMultipartTextMessage(String number, String center, ArrayList<String> parts,
            ArrayList<PendingIntent> sent, ArrayList<PendingIntent> delivery) {
        if (sent.size() != parts.size()) throw new AssertionError("missing part callbacks");
        submissions++;
        sentSubscription = subscription;
        for (PendingIntent callback : sent) callback.deliver(result);
    }
    public ArrayList<String> divideMessage(String body) {
        ArrayList<String> parts = new ArrayList<>();
        for (int i = 0; i < segments; i++) parts.add("fixture");
        return parts;
    }
}
