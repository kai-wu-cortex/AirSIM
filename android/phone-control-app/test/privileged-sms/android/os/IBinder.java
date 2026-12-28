package android.os;

public interface IBinder {
    interface DeathRecipient { void binderDied(); }
    default boolean isBinderAlive() { return true; }
    default void linkToDeath(DeathRecipient recipient, int flags) {}
}
