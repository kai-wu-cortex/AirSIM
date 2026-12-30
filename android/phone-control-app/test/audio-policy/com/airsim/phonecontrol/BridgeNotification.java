package com.airsim.phonecontrol;

final class BridgeNotification {
    static int shown;
    static void clearCall(android.content.Context context, String id) {}
    static void showCall(android.content.Context context, String id, String direction, String mode, String state, String number) { shown++; }
}
