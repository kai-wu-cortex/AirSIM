package android.content;
import android.telephony.*;
public class Context {
    private final java.io.File dir;
    private final java.util.Map<String, Object> storage = new java.util.concurrent.ConcurrentHashMap<>();
    public SharedPreferences getSharedPreferences(String file, int flags) {
        var loader = Context.class.getClassLoader();
        return (SharedPreferences) java.lang.reflect.Proxy.newProxyInstance(loader,
            new Class[]{SharedPreferences.class, SharedPreferences.Editor.class}, (proxy, method, args) -> {
                String key = args == null ? "" : file + "/" + args[0];
                return switch (method.getName()) {
                    case "getString", "getBoolean" -> storage.getOrDefault(key, args[1]);
                    case "putString", "putBoolean" -> { storage.put(key, args[1]); yield proxy; }
                    case "remove" -> { storage.remove(key); yield proxy; }
                    case "edit" -> proxy;
                    case "commit", "apply" -> true;
                    default -> throw new AssertionError(method);
                };
            });
    }
    public BroadcastReceiver receiver;
    public Context(java.io.File dir) { this.dir = dir; }
    public Context getApplicationContext() { return this; }
    public java.io.File getNoBackupFilesDir() { return dir; }
    public String getPackageName() { return "test"; }
    public int checkSelfPermission(String permission) { return "permission".equals(SmsManager.mode) ? -1 : 0; }
    public android.content.pm.PackageManager getPackageManager() { return new android.content.pm.PackageManager(); }
    public Object getSystemService(Class<?> type) {
        if (type == SmsManager.class) return new SmsManager(-1);
        if (type == SubscriptionManager.class) return new SubscriptionManager();
        throw new AssertionError();
    }
    public Intent registerReceiver(BroadcastReceiver r, IntentFilter filter, int flags) { receiver = r; return null; }
    public void unregisterReceiver(BroadcastReceiver r) { receiver = null; }
}
