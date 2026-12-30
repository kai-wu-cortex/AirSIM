package com.airsim.phonecontrol;

import android.app.ActivityManager;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.os.PowerManager;
import android.provider.Settings;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;

import java.util.function.Consumer;

import static com.airsim.phonecontrol.LocalPhoneUI.*;
import static com.airsim.phonecontrol.PhoneComponents.*;

/** Lightweight index: only construct the requested settings form when it is opened. */
final class PhoneSettings {
    enum Group {
        DEVICE("连接设备"), ROLES("默认应用"), ACCOUNT("默认通话卡"), SMS("短信接收"),
        BRIDGE("音频桥"), AUDIO("音频兼容性"), NETWORK("私有网络与端口"),
        AGENT("内置 Agent"), DIAGNOSTICS("服务诊断"), ABOUT("关于与反馈");
        final String title;
        Group(String title) { this.title = title; }
    }

    final LinearLayout body;
    private final TextView name, pairing, relay, bluetooth, bridge;

    PhoneSettings(Context c, Consumer<Group> open, Runnable showRelay, Runnable showBluetooth,
                  boolean dialer, boolean sms) {
        body = page(c, 16);
        body.addView(header(c, "设置", null));
        LinearLayout device = row(c);
        device.setBackground(ripple(c, surface(c), 14));
        device.setMinimumHeight(dp(c, 72));
        device.setPaddingRelative(dp(c, 16), dp(c, 12), dp(c, 16), dp(c, 12));
        device.setFocusable(true);
        device.setOnClickListener(v -> open.accept(Group.DEVICE));
        TextView image = text(c, "", 14, accent(c));
        image.setCompoundDrawablesRelative(icon(c, "iphone", accent(c), 22), null, null, null);
        device.addView(image, dp(c, 38), -2);
        LinearLayout copy = column(c);
        name = text(c, "iPhone", 17, textColor(c));
        medium(name);
        copy.addView(name);
        pairing = text(c, "", 13, muted(c));
        copy.addView(pairing, top(c, 3));
        device.addView(copy, flex());
        TextView arrow = text(c, "", 14, accent(c));
        arrow.setCompoundDrawablesRelative(null, null, icon(c, "next", accent(c), 18), null);
        device.addView(arrow);
        body.addView(device, top(c, 4));

        section(body, "连接与服务");
        relay = entry(body, "cloud", "云端 Relay", "", showRelay);
        divider(body);
        bluetooth = entry(body, "bluetooth", "蓝牙 VoBLE", "", showBluetooth);

        section(body, "电话与短信");
        entry(body, "sim", "默认通话卡", DefaultCallAccount.selectedLabel(c), () -> open.accept(Group.ACCOUNT));
        divider(body);
        String roles = dialer && sms ? "电话、短信" : dialer ? "电话" : sms ? "短信" : "未设置";
        entry(body, "apps", "默认应用", roles, () -> open.accept(Group.ROLES));

        section(body, "音频与权限");
        bridge = entry(body, "audio", "音频桥", "", () -> open.accept(Group.BRIDGE));
        divider(body);
        entry(body, "bolt", "后台运行", backgroundStatus(c), () -> openAppSettings(c));
        divider(body);
        String policy = "auto".equals(AppConfig.callAudioVolumeSelection(c)) ? "自动" : "自定义";
        entry(body, "hearing", "音频兼容性", policy, () -> open.accept(Group.AUDIO));

        section(body, "更多");
        entry(body, "wifi", "私有网络与端口", "", () -> open.accept(Group.NETWORK));
        divider(body);
        entry(body, "status", RuntimeMode.agentLabel(c), "来电提醒", () -> open.accept(Group.AGENT));
        divider(body);
        entry(body, "sms", "短信接收", "收件箱兜底", () -> open.accept(Group.SMS));
        divider(body);
        entry(body, "debug", "服务诊断", "心跳与日志", () -> open.accept(Group.DIAGNOSTICS));
        divider(body);
        entry(body, "info", "关于与反馈", "", () -> open.accept(Group.ABOUT));
    }

    void bind(int count, boolean authenticated, boolean stored, String relayState, String privilege) {
        update(name, count > 1 ? "iPhone ×" + count : "iPhone");
        String state = count > 0 ? "已配对" : "添加设备";
        if (authenticated) state = count <= 1 ? "蓝牙已连接" : "已配对 · 蓝牙已连接";
        else if (count == 0 && stored) state = "蓝牙已配对";
        update(pairing, state);
        update(relay, relayState);
        relay.setTextColor("需检查".equals(relayState) ? error(body.getContext()) : muted(body.getContext()));
        update(bluetooth, authenticated ? "已认证" : stored ? "已配对" : "待认证");
        update(bridge, privilege.isBlank() ? "待连接" : privilege);
    }

    private static void update(TextView view, String value) {
        if (!value.contentEquals(view.getText())) view.setText(value);
    }

    private static String backgroundStatus(Context context) {
        ActivityManager activity = context.getSystemService(ActivityManager.class);
        if (activity != null && activity.isBackgroundRestricted()) return "受限制";
        PowerManager power = context.getSystemService(PowerManager.class);
        if (power != null && power.isIgnoringBatteryOptimizations(context.getPackageName())) return "已豁免省电";
        return "系统管理";
    }

    private static void openAppSettings(Context c) {
        try {
            c.startActivity(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.parse("package:" + c.getPackageName())));
        } catch (android.content.ActivityNotFoundException | SecurityException e) {
            Toast.makeText(c, "请在系统应用信息中检查后台运行限制", Toast.LENGTH_LONG).show();
        }
    }
}
