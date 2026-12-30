package com.airsim.phonecontrol;

import android.content.Context;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.view.Gravity;
import android.view.View;
import android.widget.LinearLayout;
import android.widget.TextView;

import java.util.function.Consumer;

import static com.airsim.phonecontrol.LocalPhoneUI.*;
import static com.airsim.phonecontrol.PhoneComponents.*;

/** One compact overview, updated in place while visible. No connection or dialing side effects. */
final class StandaloneDashboard {
    enum Link { PAIR, LAN, CALL, SMS, BLUETOOTH, RELAY, AUDIO, PRIVILEGE, FLOW, AGENT, LOGS }
    record State(int peers, boolean lanReady, boolean bleActive, boolean blePaired, boolean relayConfigured,
                 String relay, boolean relayError, String privilege, boolean bridge, boolean dialer,
                 boolean canCall, boolean canReceive, boolean canSend, boolean agent, String agentStatus,
                 CallDiagnosticFlow.Snapshot call) {}

    private final Context context;
    final LinearLayout body;
    final TextView cloudSMS;
    private final TextView heading, route, peer, pairButton, modeText;
    private final TextView calls, messages, bluetooth, relay, pcm, channel, flow, agent;
    private final LinearLayout modes, path;
    private final Consumer<Link> open;
    private final Consumer<String> setMode;
    private HostStatusPresentation.Connection connection;

    StandaloneDashboard(Context c, String recent, Consumer<Link> open, Consumer<String> setMode) {
        this.context = c;
        this.open = open;
        this.setMode = setMode;
        body = page(c, 16);
        LinearLayout bar = header(c, "AirSIM", null);
        bar.addView(action(c, "qr", "配对 iPhone", () -> open.accept(Link.PAIR)));
        body.addView(bar);
        heading = text(c, "", 25, textColor(c));
        heading.setTypeface(Typeface.DEFAULT_BOLD);
        heading.setAccessibilityHeading(true);
        heading.setCompoundDrawablePadding(dp(c, 8));
        LinearLayout.LayoutParams headline = new LinearLayout.LayoutParams(-2, -2);
        headline.topMargin = dp(c, 4);
        body.addView(heading, headline);

        path = row(c);
        path.setMinimumHeight(dp(c, 48));
        path.setPaddingRelative(dp(c, 10), dp(c, 6), dp(c, 10), dp(c, 6));
        GradientDrawable base = shape(c, raised(c), 14);
        base.setStroke(dp(c, 1), line(c));
        path.setBackground(base);
        path.setForeground(ripple(c, 0, 14));
        path.setFocusable(true);
        path.setOnClickListener(v -> open.accept(routeLink()));
        String deviceName = AndroidAgentIdentity.deviceName();
        int routeSize = c.getResources().getConfiguration().screenWidthDp < 380 ? 12 : 13;
        TextView phone = text(c, deviceName.isBlank() ? "安卓" : deviceName, routeSize, textColor(c));
        phone.setCompoundDrawablesRelative(icon(c, "android", textColor(c), 18), null, null, null);
        phone.setCompoundDrawablePadding(dp(c, 6));
        phone.setMaxLines(2);
        phone.setEllipsize(android.text.TextUtils.TruncateAt.END);
        path.addView(phone, new LinearLayout.LayoutParams(0, -2, 2f));
        connector();
        route = text(c, "", routeSize, accent(c));
        route.setGravity(Gravity.CENTER);
        route.setCompoundDrawablePadding(dp(c, 4));
        route.setMaxWidth(c.getResources().getDisplayMetrics().widthPixels / 4);
        path.addView(route);
        connector();
        peer = text(c, "iPhone", routeSize, textColor(c));
        peer.setGravity(Gravity.END | Gravity.CENTER_VERTICAL);
        peer.setCompoundDrawablesRelative(null, null, icon(c, "iphone", textColor(c), 18), null);
        peer.setCompoundDrawablePadding(dp(c, 6));
        peer.setMaxWidth(c.getResources().getDisplayMetrics().widthPixels / 4);
        path.addView(peer, -2, -2);
        body.addView(path, top(c, 11));
        pairButton = button(c, "配对 iPhone", true);
        pairButton.setOnClickListener(v -> open.accept(Link.PAIR));
        body.addView(pairButton, top(c, 12));

        body.addView(rule(c), top(c, 14));
        boolean stacked = c.getResources().getConfiguration().screenWidthDp < 360
                || c.getResources().getConfiguration().fontScale > 1.15f;
        LinearLayout alerts = stacked ? column(c) : row(c);
        TextView label = text(c, "来电提醒", 14, textColor(c));
        medium(label);
        label.setPaddingRelative(0, 0, dp(c, 28), stacked ? dp(c, 8) : 0);
        alerts.addView(label);
        modes = pair(c, "iPhone 优先", "两端提醒", false,
                () -> changeMode(AppConfig.MODE_REMOTE_SILENT), () -> changeMode(AppConfig.MODE_LOCAL_AND_PUSH));
        if (stacked) alerts.addView(modes, -1, -2);
        else alerts.addView(modes, flex());
        body.addView(alerts, top(c, 12));
        modeText = text(c, "", 13, muted(c));
        body.addView(modeText, top(c, 6));
        displayMode(AppConfig.mode(c));
        body.addView(rule(c), top(c, 11));

        section(body, "服务状态");
        calls = field("call", "通话", Link.CALL);
        divider(body);
        messages = field("sms", "短信", Link.SMS);
        cloudSMS = text(c, "", 13, muted(c));
        cloudSMS.setPaddingRelative(dp(c, 35), 0, dp(c, 8), dp(c, 8));
        cloudSMS.setVisibility(View.GONE);
        body.addView(cloudSMS);
        divider(body);
        bluetooth = field("bluetooth", "蓝牙 VoBLE", Link.BLUETOOTH);
        divider(body);
        relay = field("cloud", "云端 Relay", Link.RELAY);
        divider(body);
        pcm = field("audio", "音频桥", Link.AUDIO);
        divider(body);
        channel = field("privilege", "权限通道", Link.PRIVILEGE);
        divider(body);
        flow = field(null, "通话诊断", Link.FLOW);
        section(body, "本机服务");
        agent = field("status", RuntimeMode.agentLabel(c), Link.AGENT);
        divider(body);
        TextView activity = entry(body, "history", "最近活动", recent, () -> open.accept(Link.LOGS));
        activity.setMaxLines(2);
        activity.setEllipsize(android.text.TextUtils.TruncateAt.END);
    }

    private View rule(Context c) {
        View view = new View(c);
        view.setBackgroundColor(line(c));
        view.setMinimumHeight(dp(c, 1));
        return view;
    }

    private void connector() {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, dp(context, 1), .30f);
        lp.setMarginStart(dp(context, 5));
        lp.setMarginEnd(dp(context, 5));
        path.addView(rule(context), lp);
    }

    private Link routeLink() {
        if (connection == null || connection.needsPairing()) return Link.PAIR;
        return switch (connection.symbol()) {
            case "bluetooth" -> Link.BLUETOOTH;
            case "cloud" -> Link.RELAY;
            case "call" -> Link.FLOW;
            default -> Link.LAN;
        };
    }

    private void changeMode(String mode) {
        setMode.accept(mode);
        displayMode(mode);
    }

    private void displayMode(String mode) {
        boolean local = AppConfig.MODE_LOCAL_AND_PUSH.equals(mode);
        select(modes, local ? 1 : 0, false);
        modeText.setText(local ? "来电时本机和 iPhone 同时提醒" : "来电时优先在 iPhone 响铃");
    }

    private TextView field(String icon, String name, Link link) {
        return entry(body, icon, name, "", () -> open.accept(link));
    }

    private static void value(TextView field, String value, int color) {
        if (!value.contentEquals(field.getText())) field.setText(value);
        if (field.getCurrentTextColor() != color) field.setTextColor(color);
    }

    void bind(State s) {
        Context c = context;
        int normal = muted(c);
        int good = success(c);
        int attention = warning(c);
        String active = s.call() != null && !s.call().ended() ? s.call().transport() : "";
        var next = HostStatusPresentation.connection(s.peers() > 0, s.lanReady(), s.bleActive(),
                s.blePaired(), s.relayConfigured(), s.relayError(), active);
        if (!next.equals(connection)) {
            connection = next;
            String symbol = connection.symbol();
            heading.setText(connection.heading());
            heading.setCompoundDrawablesRelative(null, null, icon(c, symbol, accent(c), 23), null);
            route.setText(connection.transport());
            route.setCompoundDrawablesRelative(null, null, connection.needsPairing() ? null :
                    icon(c, symbol, accent(c), 16), null);
            pairButton.setVisibility(connection.needsPairing() ? View.VISIBLE : View.GONE);
        }
        value(peer, s.peers() > 1 ? "iPhone ×" + s.peers() : "iPhone", textColor(c));
        boolean ready = s.dialer() && s.canCall();
        value(calls, !s.dialer() ? "设置默认电话" : ready ? "可用" : "缺少权限", ready ? good : attention);
        boolean sms = s.canSend() && s.canReceive();
        value(messages, sms ? "收发已授权" : s.canReceive() ? "仅接收" : s.canSend() ? "仅发送" : "待授权",
                sms ? normal : attention);
        value(bluetooth, s.bleActive() ? "已认证" : s.blePaired() ? "已配对" : "待认证", normal);
        value(relay, s.relay(), s.relayError() ? error(c) : normal);
        value(pcm, s.bridge() ? "运行中" : "待启动", s.bridge() ? good : attention);
        value(channel, s.privilege().isBlank() ? "待连接" : s.privilege(), s.privilege().isBlank() ? attention : normal);
        var result = CallFlowPresentation.summary(s.call());
        value(flow, result.compact(), switch (result.state()) {
            case ERROR -> error(c);
            case WARNING -> attention;
            default -> normal;
        });
        value(agent, s.agent() ? "在线" : s.agentStatus(), s.agent() ? good : normal);
    }
}
