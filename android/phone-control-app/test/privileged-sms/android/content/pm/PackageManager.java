package android.content.pm;

public class PackageManager {
    public int installedUid = 10001, securityCenterFlags = 1, readSms = -1;
    public int getPackageUid(String pkg, int flags) { return installedUid; }
    public int checkPermission(String permission, String pkg) {
        if (!"android.permission.READ_SMS".equals(permission)) throw new AssertionError(permission);
        return readSms;
    }
    public ApplicationInfo getApplicationInfo(String pkg, int flags) throws NameNotFoundException {
        ApplicationInfo info = new ApplicationInfo();
        if ("com.miui.securitycenter".equals(pkg)) {
            if (securityCenterFlags < 0) throw new NameNotFoundException();
            info.flags = securityCenterFlags;
        }
        return info;
    }
    public static final class NameNotFoundException extends Exception {}
}
