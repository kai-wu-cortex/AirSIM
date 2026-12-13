package com.airsim.bridge;

import android.content.AttributionSource;
import android.content.ContextWrapper;
import android.os.Process;

/** UID-owned attribution for the root/Shizuku app_process, which has no application Context. */
final class ShellAttributionContext extends ContextWrapper {
    private final int uid;
    private final String packageName;

    ShellAttributionContext() {
        super(null);
        uid = Process.myUid();
        packageName = packageNameForUid(uid);
        if (packageName == null) throw new IllegalArgumentException("root or shell UID required");
    }

    static String packageNameForUid(int uid) {
        if (uid == 0) return "root";
        return uid >= 0 && uid % 100_000 == 2000 ? "com.android.shell" : null;
    }

    @Override public String getPackageName() { return packageName; }
    @Override public String getOpPackageName() { return packageName; }
    @Override public String getAttributionTag() { return null; }

    @Override public AttributionSource getAttributionSource() {
        return new AttributionSource.Builder(uid).setPackageName(packageName).build();
    }

    // Android 14+ resolves device-specific audio sessions from this Context. The
    // headless shell process belongs to the physical device, with no base to delegate to.
    @Override public int getDeviceId() { return 0; }
}
