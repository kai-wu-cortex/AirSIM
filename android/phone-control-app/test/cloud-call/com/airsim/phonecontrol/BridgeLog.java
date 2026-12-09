package com.airsim.phonecontrol;

public final class BridgeLog {
    static final java.util.List<String> messages = new java.util.concurrent.CopyOnWriteArrayList<>();
    private BridgeLog() {}
    public static String read() { return String.join("\n", messages); }
    public static void debug(String ignored) {}
    public static void info(String message) { messages.add(message); }
    public static void error(String message, Throwable error) { messages.add(message); }
}
