package android.content;
public class Intent {
    private final String action;
    private int index;
    public Intent(String action) { this.action = action; }
    public String getAction() { return action; }
    public Intent setPackage(String pkg) { return this; }
    public Intent putExtra(String key, int value) { index = value; return this; }
    public int getIntExtra(String key, int fallback) { return "segment".equals(key) ? index : fallback; }
}
