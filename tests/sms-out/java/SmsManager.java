package android.telephony;
import java.util.ArrayList;
import android.app.PendingIntent;
import org.json.*;

public record SmsManager(int id) {
    public static String mode;
    public static final JSONArray calls = new JSONArray();
    public SmsManager createForSubscriptionId(int id) { return new SmsManager(id); }
    public int getSubscriptionId() { return "default".equals(mode) ? 999 : id; }
    public ArrayList<String> divideMessage(String body) {
        var parts = new ArrayList<String>();
        for (int i=0;i<body.length();i+=70) parts.add(body.substring(i, Math.min(i+70,body.length())));
        return parts;
    }
    public void sendTextMessage(String number, String sc, String body, PendingIntent sent, PendingIntent delivered) {
        submit(number, body, 1);
        sent.send();
    }
    public void sendMultipartTextMessage(String number, String sc, ArrayList<String> parts,
                                         ArrayList<PendingIntent> sent, ArrayList<PendingIntent> delivered) {
        submit(number, String.join("", parts), parts.size());
        java.util.Collections.reverse(sent);
        for (PendingIntent p : sent) { p.send(); p.send(); }
    }
    private void submit(String number, String body, int segments) {
        calls.put(new JSONObject().put("number", number).put("body",body).put("sub",id).put("segments",segments));
        if ("crash".equals(mode)) {
            System.out.print(new JSONObject().put("calls", calls));
            System.out.flush();
            Runtime.getRuntime().halt(42);
        }
    }
}
