package android.app;

public final class AppOpsManager {
    public static final int MODE_ALLOWED = 0, MODE_DEFAULT = 3;
    public int mode = MODE_DEFAULT;
    public static String permissionToOp(String permission) {
        return "android.permission.MANAGE_ONGOING_CALLS".equals(permission) ? "android:manage_ongoing_calls" : null;
    }
    public int unsafeCheckOpRawNoThrow(String op, int uid, String pkg) { return mode; }
}
