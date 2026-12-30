package com.airsim.phonecontrol;

final class BackgroundCalls {
    static boolean enabled, defaultDialer, observed;
    static boolean enabled(android.content.Context context) { return enabled; }
    static boolean defaultDialer(android.content.Context context) { return defaultDialer; }
    static void receivedCall() { observed = true; }
}
