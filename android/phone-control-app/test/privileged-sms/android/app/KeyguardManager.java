package android.app;

public final class KeyguardManager {
    public boolean locked;
    public boolean unavailable;
    public boolean isKeyguardLocked() {
        if (unavailable) throw new IllegalStateException();
        return locked;
    }
}
