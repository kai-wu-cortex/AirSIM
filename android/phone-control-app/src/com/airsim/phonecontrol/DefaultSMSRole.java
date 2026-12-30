package com.airsim.phonecontrol;

import android.app.Activity;
import android.app.role.RoleManager;
import android.content.Context;
import android.provider.Telephony;

final class DefaultSMSRole {
  static boolean held(Context context) {
    return RuntimeMode.isStandalone(context)
        && context.getPackageName().equals(Telephony.Sms.getDefaultSmsPackage(context));
  }

  static void request(Activity activity) {
    if (BackgroundCalls.enabled(activity)) {
      android.widget.Toast.makeText(activity, "后台模式保留原短信应用，可在设置中切换为标准模式",
          android.widget.Toast.LENGTH_LONG).show();
      return;
    }
    RoleManager roles = activity.getSystemService(RoleManager.class);
    if (roles == null || !roles.isRoleAvailable(RoleManager.ROLE_SMS)) {
      android.widget.Toast.makeText(activity, "此设备没有可用的默认短信应用设置", android.widget.Toast.LENGTH_LONG)
          .show();
      return;
    }
    try {
      activity.startActivityForResult(roles.createRequestRoleIntent(RoleManager.ROLE_SMS), 175);
    } catch (RuntimeException e) {
      android.widget.Toast.makeText(
              activity, "无法打开默认短信设置，请在系统默认应用中选择 AirSIM", android.widget.Toast.LENGTH_LONG)
          .show();
    }
  }

  static void require(Context context) {
    if (!held(context)) throw new SecurityException("请先将 AirSIM 设为默认短信应用");
  }
}
