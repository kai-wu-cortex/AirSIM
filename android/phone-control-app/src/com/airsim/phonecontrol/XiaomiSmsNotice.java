package com.airsim.phonecontrol;

import android.app.Activity;
import android.app.AlertDialog;
import android.view.View;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Shared between the message list (warnings only) and SMS settings (full status). */
final class XiaomiSmsNotice extends LinearLayout {
  private static final ExecutorService CHECKS = Executors.newSingleThreadExecutor();
  private final Activity activity;
  private final Runnable reloadMessages;
  private volatile int generation;
  private XiaomiSmsPermission.State state = XiaomiSmsPermission.State.NOT_APPLICABLE;

  XiaomiSmsNotice(Activity activity, Runnable reloadMessages) {
    super(activity);
    this.activity = activity;
    this.reloadMessages = reloadMessages;
    setOrientation(VERTICAL);
    setVisibility(GONE);
    if (reloadMessages != null) {
      int inset = LocalPhoneUI.dp(activity, 14);
      setPadding(inset, inset, inset, inset);
      setBackground(LocalPhoneUI.shape(activity, LocalPhoneUI.surface(activity), 16));
    }
  }

  @Override protected void onAttachedToWindow() {
    super.onAttachedToWindow();
    refresh();
  }

  @Override protected void onDetachedFromWindow() {
    generation++;
    super.onDetachedFromWindow();
  }

  void refresh() {
    if (isAttachedToWindow()) update(false);
  }

  private void update(boolean confirmed) {
    int token = ++generation;
    var app = activity.getApplicationContext();
    CHECKS.execute(() -> {
      if (token != generation) return;
      var result = confirmed ? XiaomiSmsPermission.allowAfterConfirmation(app)
                             : XiaomiSmsPermission.check(app);
      boolean canAssist = result.limited() && ShizukuBridgeManager.hasSmsPermissionChannel();
      activity.runOnUiThread(() -> {
        if (token != generation || !isAttachedToWindow() || activity.isDestroyed()
            || activity.isFinishing()) return;
        render(result, canAssist);
        if (confirmed) {
          boolean success = result == XiaomiSmsPermission.State.ALLOWED;
          Toast.makeText(activity, success ? "已开启通知类短信读取权限" : "未能确认开启，请在系统设置中检查",
              Toast.LENGTH_LONG).show();
          if (success && reloadMessages != null) reloadMessages.run();
        }
      });
    });
  }

  boolean applicable() { return state != XiaomiSmsPermission.State.NOT_APPLICABLE; }

  void openSettings() {
    if (!XiaomiSmsPermission.openSettings(activity))
      Toast.makeText(activity, "请打开系统设置 → 应用管理 → AirSIM → 权限管理 → 通知类短信",
          Toast.LENGTH_LONG).show();
  }

  private void render(XiaomiSmsPermission.State result, boolean canAssist) {
    state = result;
    removeAllViews();
    if (!applicable() || (reloadMessages != null && !state.limited())) {
      setVisibility(GONE);
      return;
    }
    setVisibility(VISIBLE);
    String text = switch (state) {
      case BLOCKED -> "小米未开启「通知类短信」权限，验证码和服务号短信可能被隐藏。";
      case FOREGROUND -> "「通知类短信」仅允许在前台读取，后台可能漏收验证码和服务号短信。";
      case ALLOWED -> "小米通知类短信 · 已允许读取";
      default -> "小米通知类短信 · 请在系统设置中确认";
    };
    addView(LocalPhoneUI.text(activity, text, 14,
        state.limited() ? LocalPhoneUI.warning(activity) : LocalPhoneUI.muted(activity)));
    LinearLayout actions = LocalPhoneUI.row(activity);
    TextView manual = LocalPhoneUI.button(activity, "权限设置", false);
    manual.setOnClickListener(v -> openSettings());
    actions.addView(manual, new LayoutParams(0, -2, 1));
    if (canAssist) {
      TextView assist = LocalPhoneUI.button(activity, "辅助开启", true);
      assist.setOnClickListener(v -> confirm(assist));
      LayoutParams params = new LayoutParams(0, -2, 1);
      params.setMarginStart(LocalPhoneUI.dp(activity, 8));
      actions.addView(assist, params);
    }
    addView(actions, LocalPhoneUI.top(activity, 10));
  }

  private void confirm(View button) {
    new AlertDialog.Builder(activity)
        .setTitle("允许 AirSIM 读取通知类短信？")
        .setMessage("将通过已授权的 Shizuku 或 Root 为 AirSIM 开启此项权限。验证码和服务号短信可能按现有设置同步到已配对设备。你可以随时在系统权限设置中关闭。")
        .setNegativeButton("取消", null)
        .setPositiveButton("确认开启", (dialog, which) -> {
          if (!button.isAttachedToWindow() || !state.limited()) return;
          button.setEnabled(false);
          update(true);
        })
        .show();
  }
}
