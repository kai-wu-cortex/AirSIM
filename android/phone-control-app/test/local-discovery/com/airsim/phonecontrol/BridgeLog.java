package com.airsim.phonecontrol;
final class BridgeLog {
    static final java.util.List<String> messages = new java.util.ArrayList<>();
    static void info(String value) { messages.add(value); }
    static void error(String value, Throwable error) { messages.add(value + ": " + error); }
}
