package android.os;
/** Queue only the OS boundary; the production guard and Telecom repository run unchanged. */
public final class Handler {
    private static final java.util.Queue<Runnable> tasks = new java.util.concurrent.ConcurrentLinkedQueue<>();
    public Handler(Looper ignored) {}
    public boolean post(Runnable task) { tasks.add(task); return true; }
    public boolean postDelayed(Runnable task, long delay) { return post(task); }
    public static void drain() { Runnable task; while ((task = tasks.poll()) != null) task.run(); }
}
