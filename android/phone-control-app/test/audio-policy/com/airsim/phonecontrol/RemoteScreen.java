package com.airsim.phonecontrol;

/** No display or privileged power service in JVM audio tests. */
final class RemoteScreen {
    static void added(android.content.Context context, String id) {}
    static void update(android.content.Context context, android.telecom.Call call, boolean owned) {}
}
