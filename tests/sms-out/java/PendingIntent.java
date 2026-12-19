package android.app;
import android.content.*;
public record PendingIntent(Context context, Intent intent) {
    public static PendingIntent getBroadcast(Context c, int n, Intent i, int flags) { return new PendingIntent(c,i); }
    public void send() { context.receiver.onReceive(context, intent); }
    public void cancel() {}
}
