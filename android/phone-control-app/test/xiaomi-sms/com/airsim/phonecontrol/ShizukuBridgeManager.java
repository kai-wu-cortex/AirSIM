package com.airsim.phonecontrol;

final class ShizukuBridgeManager {
    static boolean ready;
    static int reads, writes, mode = -1;
    static boolean hasSmsPermissionChannel() { return ready; }
    static int notificationSmsMode(boolean confirmed) {
        if (!ready) throw new AssertionError("inactive channel used");
        if (confirmed) { writes++; mode = 0; }
        else reads++;
        return mode;
    }
}
