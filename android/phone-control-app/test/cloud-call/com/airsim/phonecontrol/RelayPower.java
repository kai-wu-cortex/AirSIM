package com.airsim.phonecontrol;

/** Exercise the real session/lease lifetime without using a device PowerManager. */
final class RelayPower {
    static int held, acquired, released;
    static RelayPowerLease call(android.content.Context ignored) {
        return new RelayPowerLease(duration -> {
            held = 1;
            acquired++;
        }, () -> {
            held = 0;
            released++;
        }, 90_000);
    }
    static RelayPowerLease sync(android.content.Context ignored) {
        return new RelayPowerLease(duration -> {}, () -> {}, 20_000);
    }
}
