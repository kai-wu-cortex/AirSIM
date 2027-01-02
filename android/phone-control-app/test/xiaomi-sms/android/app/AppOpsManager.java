package android.app;

public final class AppOpsManager {
    public int mode, checks;
    public int checkOpNoThrow(int op, int uid, String pkg) {
        if (op != 10018 || uid != android.os.Process.myUid() || !"com.airsim.fixture".equals(pkg))
            throw new AssertionError("wrong package, UID or op");
        checks++;
        if (mode < 0) throw new SecurityException("hidden API unavailable");
        return mode;
    }
}
