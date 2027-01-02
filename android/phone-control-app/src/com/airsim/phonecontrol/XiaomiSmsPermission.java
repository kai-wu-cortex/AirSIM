package com.airsim.phonecontrol;

import android.Manifest;
import android.app.AppOpsManager;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Process;
import android.provider.Settings;

/** The Xiaomi notification-SMS permission is independent of Android READ_SMS. */
final class XiaomiSmsPermission {
  private static final String SECURITY_CENTER = "com.miui.securitycenter";

  enum State {
    NOT_APPLICABLE, UNKNOWN, ALLOWED, BLOCKED, FOREGROUND;

    boolean limited() { return this == BLOCKED || this == FOREGROUND; }
  }

  private XiaomiSmsPermission() {}

  private static boolean supported(Context context) {
    if (!NotificationSmsAppOps.isXiaomi(Build.MANUFACTURER, Build.BRAND)
        || context.checkSelfPermission(Manifest.permission.READ_SMS) != PackageManager.PERMISSION_GRANTED)
      return false;
    // A Xiaomi handset may be running a third-party Android ROM without MIUI AppOps.
    try {
      ApplicationInfo info = context.getPackageManager().getApplicationInfo(SECURITY_CENTER, 0);
      return (info.flags & (ApplicationInfo.FLAG_SYSTEM | ApplicationInfo.FLAG_UPDATED_SYSTEM_APP)) != 0;
    } catch (PackageManager.NameNotFoundException | RuntimeException ignored) {
      return false;
    }
  }

  private static State mode(int value) {
    return switch (value) {
      case AppOpsManager.MODE_ALLOWED -> State.ALLOWED;
      case AppOpsManager.MODE_IGNORED, AppOpsManager.MODE_ERRORED -> State.BLOCKED;
      case AppOpsManager.MODE_FOREGROUND -> State.FOREGROUND;
      default -> State.UNKNOWN; // MODE_DEFAULT alone does not prove an effective denial.
    };
  }

  private static State appMode(Context context) {
    try {
      AppOpsManager ops = context.getSystemService(AppOpsManager.class);
      if (ops != null) {
        Object value = AppOpsManager.class
            .getMethod("checkOpNoThrow", int.class, int.class, String.class)
            .invoke(ops, NotificationSmsAppOps.OP, Process.myUid(), context.getPackageName());
        if (value instanceof Integer result) return mode(result);
      }
    } catch (ReflectiveOperationException | RuntimeException | LinkageError ignored) {
      // The integer overload is not public on every ROM.
    }
    return State.UNKNOWN;
  }

  /** Worker thread only. Never requests privileges or changes settings. */
  static State check(Context context) {
    if (!supported(context)) return State.NOT_APPLICABLE;
    State state = appMode(context);
    if (state == State.UNKNOWN && ShizukuBridgeManager.hasSmsPermissionChannel())
      return mode(ShizukuBridgeManager.notificationSmsMode(false));
    return state;
  }

  /** Only called from the positive button of the explicit confirmation dialog. */
  static State allowAfterConfirmation(Context context) {
    State previous = check(context);
    if (!previous.limited() || !ShizukuBridgeManager.hasSmsPermissionChannel()) return previous;
    State verified = mode(ShizukuBridgeManager.notificationSmsMode(true));
    State current = appMode(context);
    return current == State.UNKNOWN ? verified : current;
  }

  static boolean openSettings(Context context) {
    try {
      context.startActivity(new Intent("miui.intent.action.APP_PERM_EDITOR")
          .setPackage(SECURITY_CENTER)
          .putExtra("extra_pkgname", context.getPackageName())
          .putExtra("extra_package_uid", Process.myUid()));
      return true;
    } catch (RuntimeException unavailable) {
      try {
        context.startActivity(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.parse("package:" + context.getPackageName())));
        return true;
      } catch (RuntimeException ignored) {
        return false;
      }
    }
  }
}
