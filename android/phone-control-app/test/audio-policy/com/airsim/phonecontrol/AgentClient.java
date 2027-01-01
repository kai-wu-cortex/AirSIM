package com.airsim.phonecontrol;

/** No external event transport during JVM audio lifecycle tests. */
final class AgentClient {
    AgentClient(android.content.Context context) {}
    static final java.util.concurrent.BlockingQueue<String> interruptions = new java.util.concurrent.LinkedBlockingQueue<>();
    void sendEvent(String value, boolean resourceUnavailable) {
        if (resourceUnavailable) interruptions.add(value);
    }
}
