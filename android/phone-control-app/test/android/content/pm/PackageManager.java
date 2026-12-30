package android.content.pm;
public final class PackageManager {
    public static final int COMPONENT_ENABLED_STATE_DEFAULT = 0, COMPONENT_ENABLED_STATE_ENABLED = 1, DONT_KILL_APP = 1;
    private int component;
    public int getComponentEnabledSetting(android.content.ComponentName name) { return component; }
    public void setComponentEnabledSetting(android.content.ComponentName name, int state, int flags) { component = state; }
    public static final int PERMISSION_GRANTED = 0;
    public final java.util.Set<String> features = new java.util.HashSet<>();
    public boolean hasSystemFeature(String feature) { return features.contains(feature); }
    public PackageInfo info;
    public PackageInfo getPackageInfo(String name, int flags) throws Exception {
        if (info == null) throw new Exception("not found");
        return info;
    }
}
