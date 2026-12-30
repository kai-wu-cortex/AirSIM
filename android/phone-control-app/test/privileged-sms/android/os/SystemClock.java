package android.os;

public final class SystemClock {
    public static long uptimeMillis() { return 10000; }
    public static long elapsedRealtime() { return System.nanoTime() / 1_000_000L; }
}
