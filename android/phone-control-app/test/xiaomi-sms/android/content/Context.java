package android.content;

public final class Context {
    public final android.content.pm.PackageManager pm = new android.content.pm.PackageManager();
    public final android.app.AppOpsManager ops = new android.app.AppOpsManager();
    public final java.util.List<Intent> attempts = new java.util.ArrayList<>();
    public int failures;
    public int checkSelfPermission(String name) { return pm.checkPermission(name, getPackageName()); }
    public String getPackageName() { return "com.airsim.fixture"; }
    public android.content.pm.PackageManager getPackageManager() { return pm; }
    public <T> T getSystemService(Class<T> type) { return type.cast(ops); }
    public void startActivity(Intent intent) {
        attempts.add(intent);
        if (attempts.size() <= failures) throw new SecurityException("settings blocked");
    }
}
