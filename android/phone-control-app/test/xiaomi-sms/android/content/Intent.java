package android.content;

public class Intent {
    public final String action;
    public String pkg;
    public android.net.Uri data;
    public final java.util.Map<String, Object> extras = new java.util.HashMap<>();
    public Intent(String action) { this.action = action; }
    public Intent(String action, android.net.Uri uri) { this(action); data = uri; }
    public Intent setPackage(String name) { pkg = name; return this; }
    public Intent putExtra(String key, String value) { extras.put(key, value); return this; }
    public Intent putExtra(String key, int value) { extras.put(key, value); return this; }
}
