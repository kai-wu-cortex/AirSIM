package com.airsim.phonecontrol;

import android.app.ActivityManager;
import android.content.Context;
import android.content.Intent;
import android.graphics.Canvas;
import android.graphics.DashPathEffect;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.Typeface;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;
import android.provider.Settings;
import android.view.Gravity;
import android.view.View;
import android.widget.LinearLayout;
import android.widget.PopupMenu;
import android.widget.ScrollView;
import android.widget.Switch;
import android.widget.TextView;
import android.widget.Toast;

import org.json.JSONObject;

import java.text.DateFormat;
import java.util.Date;
import java.util.concurrent.Executor;

import static android.view.ViewGroup.LayoutParams.MATCH_PARENT;
import static android.view.ViewGroup.LayoutParams.WRAP_CONTENT;
import static com.airsim.phonecontrol.LocalPhoneUI.*;
import static com.airsim.phonecontrol.RelayPathStatus.*;

/** Read-only diagnostics. The only switch here belongs to a local example. */
final class RelayPathPanel extends ScrollView {
    private final Context context;
    private final Executor worker;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private final Runnable nextCheck = this::refresh;
    private final TextView mode, timestamp, guidance, wakeTitle, wakeStatus, batterySettings;
    private final TextView[] names = new TextView[3], states = new TextView[3];
    private final Switch exampleWake;
    private final LinearLayout channels;
    private final TextView[] readings = new TextView[3];
    private final Diagram diagram;
    private Scenario scenario = Scenario.LIVE;
    private int generation;
    private boolean pending;

    RelayPathPanel(Context context, Executor worker) {
        super(context);
        this.context = context;
        this.worker = worker;
        int inset = dp(context, 20);
        LinearLayout body = column(context);
        body.setPadding(inset, dp(context, 8), inset, dp(context, 8));
        addView(body, new ScrollView.LayoutParams(MATCH_PARENT, WRAP_CONTENT));

        boolean large = getResources().getConfiguration().fontScale > 1.25f;
        LinearLayout header = large ? column(context) : row(context);
        mode = button(context, "", false);
        mode.setOnClickListener(v -> pickMode());
        header.addView(mode, WRAP_CONTENT, WRAP_CONTENT);
        timestamp = text(context, "", 12, muted(context));
        timestamp.setGravity(large ? Gravity.START : Gravity.END);
        header.addView(timestamp, flexible(large));
        body.addView(header);

        diagram = new Diagram(context);
        diagram.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        if (!large) body.addView(diagram, MATCH_PARENT, dp(context, 74));
        LinearLayout nodes = large ? column(context) : row(context);
        for (int i = 0; i < 3; i++) {
            LinearLayout node = large ? row(context) : column(context);
            names[i] = text(context, "", 13, textColor(context));
            names[i].setTypeface(Typeface.DEFAULT_BOLD);
            states[i] = text(context, "", 12, muted(context));
            names[i].setGravity(large ? Gravity.START : Gravity.CENTER);
            states[i].setGravity(large ? Gravity.END : Gravity.CENTER);
            node.addView(names[i], large ? flexible(false) : flexible(true));
            node.addView(states[i], large ? flexible(false) : flexible(true));
            if (large) node.setPadding(0, dp(context, 8), 0, 0);
            nodes.addView(node, flexible(large));
        }
        body.addView(nodes);
        TextView traffic = text(context, "通话音频 · 指令 · 短信", 12, muted(context));
        traffic.setGravity(Gravity.CENTER);
        traffic.setPadding(0, dp(context, 8), 0, dp(context, 12));
        body.addView(traffic);
        LinearLayout wake = large ? column(context) : row(context);
        wake.setBackground(shape(context, surface(context), 16));
        int padding = dp(context, 12);
        wake.setPadding(padding, padding, padding, padding);
        LinearLayout label = column(context);
        wakeTitle = text(context, "", 14, textColor(context));
        wakeTitle.setTypeface(Typeface.DEFAULT_BOLD);
        wakeStatus = text(context, "", 13, muted(context));
        label.addView(wakeTitle);
        label.addView(wakeStatus);
        wake.addView(label, flexible(large));
        exampleWake = new Switch(context);
        exampleWake.setChecked(true);
        exampleWake.setMinHeight(dp(context, 48));
        exampleWake.setContentDescription("模拟官方唤醒，仅用于预览");
        exampleWake.setOnCheckedChangeListener((v, enabled) -> {
            if (scenario != Scenario.LIVE) render(example(scenario, enabled));
        });
        wake.addView(exampleWake, WRAP_CONTENT, WRAP_CONTENT);
        body.addView(wake);
        channels = column(context);
        channels.setOrientation(large ? LinearLayout.VERTICAL : LinearLayout.HORIZONTAL);
        channels.setPadding(0, padding, 0, 0);
        String[] titles = {"最近心跳", "控制指令", "通话媒体"};
        for (int i = 0; i < titles.length; i++) {
            LinearLayout item = column(context);
            item.setOrientation(large ? LinearLayout.HORIZONTAL : LinearLayout.VERTICAL);
            item.setGravity(Gravity.CENTER);
            TextView title = text(context, titles[i], 12, muted(context));
            readings[i] = text(context, "", 13, textColor(context));
            if (large) item.addView(title, flexible(false)); else item.addView(title);
            item.addView(readings[i]);
            channels.addView(item, flexible(large));
        }
        body.addView(channels);
        guidance = text(context, "", 14, muted(context));
        guidance.setPadding(0, padding, 0, 0);
        body.addView(guidance);
        batterySettings = button(context, "", false);
        batterySettings.setOnClickListener(v -> openAppSettings());
        LinearLayout.LayoutParams action = new LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT);
        action.topMargin = padding;
        body.addView(batterySettings, action);
        render(loading());
    }

    private static LinearLayout.LayoutParams flexible(boolean vertical) {
        return new LinearLayout.LayoutParams(vertical ? MATCH_PARENT : 0, WRAP_CONTENT, vertical ? 0 : 1);
    }

    private Background backgroundPolicy() {
        // An external Agent can be running in a different process or VM. This
        // APK's restrictions say nothing about that Agent's background access.
        try {
            if (!RuntimeMode.isStandalone(context)) return Background.UNKNOWN;
            ActivityManager activity = context.getSystemService(ActivityManager.class);
            if (activity != null && activity.isBackgroundRestricted()) return Background.RESTRICTED;
            PowerManager power = context.getSystemService(PowerManager.class);
            if (power == null) return Background.UNKNOWN;
            return power.isIgnoringBatteryOptimizations(context.getPackageName())
                    ? Background.EXEMPT : Background.OPTIMIZED;
        } catch (RuntimeException unavailable) {
            return Background.UNKNOWN;
        }
    }

    private void openAppSettings() {
        if (scenario != Scenario.LIVE || batterySettings.getVisibility() != VISIBLE) return;
        try {
            context.startActivity(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.fromParts("package", context.getPackageName(), null)));
        } catch (RuntimeException unavailable) {
            Toast.makeText(context, "请在系统设置中打开 AirSIM 的应用信息，检查耗电管理和后台联网。", Toast.LENGTH_LONG).show();
        }
    }

    private void pickMode() {
        PopupMenu menu = new PopupMenu(context, mode);
        for (Scenario option : Scenario.values()) {
            menu.getMenu().add(0, option.ordinal(), 0, option.title)
                    .setCheckable(true).setChecked(option == scenario);
        }
        menu.getMenu().setGroupCheckable(0, true, true);
        menu.setOnMenuItemClickListener(item -> {
            setScenario(Scenario.values()[item.getItemId()]);
            return true;
        });
        menu.show();
    }

    void setScenario(Scenario selected) {
        cancel();
        scenario = selected;
        if (selected == Scenario.LIVE || selected == Scenario.NO_WAKE) exampleWake.setChecked(true);
        if (selected == Scenario.LIVE) {
            refresh();
        } else {
            timestamp.setText("仅模拟\n不更改设置");
            render(example(selected, exampleWake.isChecked()));
        }
    }

    private void cancel() {
        generation++;
        ui.removeCallbacks(nextCheck);
        pending = false;
    }

    @Override protected void onAttachedToWindow() {
        super.onAttachedToWindow();
        ui.post(nextCheck);
    }

    @Override protected void onWindowVisibilityChanged(int visibility) {
        super.onWindowVisibilityChanged(visibility);
        if (visibility == VISIBLE) refresh(); else cancel();
    }

    @Override protected void onDetachedFromWindow() {
        cancel();
        super.onDetachedFromWindow();
    }

    private void refresh() {
        if (!isAttachedToWindow() || getWindowVisibility() != VISIBLE || scenario != Scenario.LIVE || pending) return;
        ui.removeCallbacks(nextCheck);
        final int ticket = ++generation;
        pending = true;
        if (timestamp.length() == 0 || exampleWake.getVisibility() == VISIBLE) {
            timestamp.setText("检查中");
            render(loading());
        }
        worker.execute(() -> {
            RelayPathStatus result;
            try {
                // Reads the agent's last heartbeat. Never forces a relay request, APNs test or registration.
                JSONObject status = new JSONObject(new AgentClient(context).pushStatus());
                result = live(status, System.currentTimeMillis(), backgroundPolicy());
            } catch (Exception ignored) {
                result = readFailed();
            }
            RelayPathStatus snapshot = result;
            ui.post(() -> {
                if (ticket != generation || !isAttachedToWindow()) return;
                pending = false;
                timestamp.setText(DateFormat.getTimeInstance(DateFormat.MEDIUM).format(new Date()));
                render(snapshot);
                ui.postDelayed(nextCheck, 5_000);
            });
        });
    }

    private void render(RelayPathStatus snapshot) {
        boolean preview = scenario != Scenario.LIVE;
        String action = preview ? "" : snapshot.backgroundAction();
        batterySettings.setText(action);
        batterySettings.setVisibility(action.isEmpty() ? GONE : VISIBLE);
        int accent = preview ? amber() : color(Link.READY, false);
        mode.setText(scenario.title + "  ▾");
        mode.setTextColor(accent);
        mode.setBackground(ripple(context, (accent & 0x00ffffff) | 0x18000000, 24));
        mode.setContentDescription("网络情景，" + scenario.title);
        exampleWake.setVisibility(preview ? VISIBLE : GONE);
        String[] titles = {"安卓", snapshot.hosted() ? "自建 Relay" : "云端 Relay", "iPhone"};
        Node[] data = {snapshot.android(), snapshot.relay(), snapshot.phone()};
        for (int i = 0; i < 3; i++) {
            names[i].setText(titles[i]);
            states[i].setText(data[i].label());
            states[i].setTextColor(color(data[i].link(), false));
        }
        diagram.status = snapshot;
        diagram.invalidate();
        wakeTitle.setText(preview ? "模拟唤醒 → APNs" : snapshot.hosted() ? "官方唤醒 → APNs" : "系统推送 · APNs");
        wakeStatus.setText(snapshot.wake().label());
        wakeStatus.setTextColor(color(snapshot.wake().link(), true));
        Channels actual = snapshot.channels();
        channels.setVisibility(preview || actual == null ? GONE : VISIBLE);
        if (!preview && actual != null) {
            readings[0].setText(actual.ageSeconds() < 0 ? "未确认" : actual.ageSeconds() + " 秒前");
            readings[0].setTextColor(color(snapshot.android().link(), false));
            readings[1].setText(actual.control().label());
            readings[1].setTextColor(color(actual.control().link(), false));
            readings[2].setText(actual.media().label());
            readings[2].setTextColor(color(actual.media().link(), false));
        }
        String help = snapshot.backgroundHelp(android.os.Build.MANUFACTURER, android.os.Build.BRAND);
        guidance.setText(help.isEmpty() ? snapshot.guidance() : snapshot.guidance() + "\n\n" + help);
    }

    private int color(Link state, boolean wake) {
        return switch (state) {
            case READY -> wake ? amber() : dark(context) ? 0xff80c7ff : 0xff0759bd;
            case WARNING -> amber();
            case FAILED -> error(context);
            default -> muted(context);
        };
    }

    private int amber() { return dark(context) ? 0xffffb960 : 0xffa44700; }

    /** Decorative only. The native labels below provide the same facts to TalkBack. */
    private final class Diagram extends View {
        private final Paint pen = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final DashPathEffect dash = new DashPathEffect(new float[]{3, 4}, 0);
        private final Path line = new Path();
        private RelayPathStatus status;

        Diagram(Context context) {
            super(context);
            pen.setStrokeCap(Paint.Cap.ROUND);
            pen.setStrokeJoin(Paint.Join.ROUND);
            pen.setStrokeWidth(1.7f);
            pen.setStyle(Paint.Style.STROKE);
        }

        @Override protected void onDraw(Canvas c) {
            super.onDraw(c);
            float scale = Math.min(getHeight() / 74f, getWidth() / 220f);
            if (scale <= 0 || status == null) return;
            c.save();
            c.scale(scale, scale);
            float unit = getWidth() / scale / 6;
            c.translate(0, getHeight() / scale / 2 - 4);
            handset(c, unit, false, status.android().link());
            handset(c, unit * 5, true, status.phone().link());
            float mid = unit * 3;
            pen.setColor(color(status.relay().link(), false));
            for (int y = -14; y <= 1; y += 15) {
                c.drawRoundRect(mid - 18, y, mid + 18, y + 12, 3, 3, pen);
                c.drawCircle(mid - 11, y + 6, 1.5f, pen);
                c.drawLine(mid - 4, y + 6, mid + 11, y + 6, pen);
            }
            arrow(c, unit + 19, mid - 25, status.android().link());
            arrow(c, mid + 25, unit * 5 - 19, status.phone().link());
            boolean available = status.relay().link() == Link.READY && status.android().link() == Link.READY;
            boolean open = available && status.wake().link() == Link.READY && status.phone().link() == Link.READY;
            Link wake = status.wake().link();
            int branch = wake == Link.FAILED ? error(context) :
                    available && wake != Link.OFF ? amber() : muted(context);
            pen.setColor(branch);
            pen.setPathEffect(open ? null : dash);
            float dest = unit * 5;
            float bell = (mid + dest) / 2;
            line.rewind();
            line.moveTo(mid, 18);
            line.quadTo(mid, 32, mid + 14, 32);
            line.lineTo(bell - 10, 32);
            line.moveTo(bell + 10, 32);
            line.lineTo(dest - 10, 32);
            line.quadTo(dest, 32, dest, 24);
            c.drawPath(line, pen);
            pen.setPathEffect(null);
            c.drawLine(dest, 24, dest - 4, 28, pen);
            c.drawLine(dest, 24, dest + 4, 28, pen);
            line.rewind();
            line.moveTo(bell - 5, 35);
            line.quadTo(bell - 3.5f, 33, bell - 3.5f, 30);
            line.cubicTo(bell - 3.5f, 25, bell + 3.5f, 25, bell + 3.5f, 30);
            line.quadTo(bell + 3.5f, 33, bell + 5, 35);
            line.close();
            c.drawPath(line, pen);
            c.drawLine(bell - 0.7f, 37.5f, bell + 0.7f, 37.5f, pen);
            if (wake == Link.OFF || wake == Link.FAILED) c.drawLine(bell - 6, 26, bell + 6, 38, pen);
            c.restore();
        }

        private void arrow(Canvas c, float x, float end, Link link) {
            pen.setColor(color(link, false));
            pen.setPathEffect(link == Link.READY ? null : dash);
            c.drawLine(x, 0, end, 0, pen);
            pen.setPathEffect(null);
            c.drawLine(x, 0, x + 4, 4, pen);
            c.drawLine(x, 0, x + 4, -4, pen);
            c.drawLine(end, 0, end - 4, 4, pen);
            c.drawLine(end, 0, end - 4, -4, pen);
        }

        private void handset(Canvas c, float x, boolean iphone, Link link) {
            pen.setColor(color(link, false));
            c.drawRoundRect(x - 12, -20, x + 12, 20, 6, 6, pen);
            c.drawLine(x - 3, -15, x + 3, -15, pen);
            c.drawLine(x - 4, 16, x + 4, 16, pen);
            if (iphone) {
                for (int i = -2; i <= 2; i++) {
                    int amplitude = 7 - Math.abs(i) * 3;
                    c.drawLine(x + 3 * i, -amplitude, x + 3 * i, amplitude, pen);
                }
            } else {
                c.drawRoundRect(x - 6, -7, x + 6, 7, 2, 2, pen);
                c.drawLine(x - 3, -2, x + 3, -2, pen);
                c.drawLine(x - 3, 2, x, 2, pen);
            }
        }
    }
}
