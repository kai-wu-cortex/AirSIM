package com.airsim.phonecontrol;
final class ShizukuBridgeManager {
    static boolean ready;
    static ShizukuBridgeManager get(android.content.Context context) { return new ShizukuBridgeManager(); }
    boolean bridgeRunning() { return ready; }
}
