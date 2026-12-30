package android.os;

public final class PowerManager {
    public boolean interactive;
    public long sleepAt;
    public boolean isInteractive() { return interactive; }
    public Runnable beforeSleep;
    public void goToSleep(long time) {
        if (beforeSleep != null) beforeSleep.run();
        sleepAt = time;
    }
}
