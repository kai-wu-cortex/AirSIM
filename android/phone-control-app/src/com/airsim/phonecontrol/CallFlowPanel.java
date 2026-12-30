package com.airsim.phonecontrol;

import android.app.Activity;
import android.app.Dialog;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.ColorDrawable;
import android.view.Gravity;
import android.view.View;
import android.view.Window;
import android.widget.ImageButton;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;

import com.airsim.phonecontrol.CallDiagnosticFlow.Node;
import com.airsim.phonecontrol.CallDiagnosticFlow.Snapshot;
import com.airsim.phonecontrol.CallDiagnosticFlow.State;
import java.util.List;

import static com.airsim.phonecontrol.LocalPhoneUI.*;
import static com.airsim.phonecontrol.PhoneComponents.*;

/** Standalone diagnostic overview. Observation never starts an audio session. */
final class CallFlowPanel {
    private final Activity host;
    final LinearLayout body;
    private final LinearLayout switcher;
    private final LinearLayout summary;
    private final LinearLayout timeline;
    private final ImageButton refresh;
    private final TextView direction;
    private final TextView transport;
    private final TextView elapsed;
    private final TextView headline;
    private final TextView description;
    private Boolean manualPrevious;
    private long lastLive = -1;
    private Snapshot displayed;
    private Dialog sheet;

    CallFlowPanel(Activity activity, Runnable export, Runnable tools) {
        host = activity;
        body = page(host, 20);
        LinearLayout bar = header(host, "调试", null);
        refresh = action(host, "refresh", "刷新检测", this::refresh);
        bar.addView(refresh);
        bar.addView(action(host, "share", "导出流程与日志", export));
        body.addView(bar);
        switcher = pair(host, "当前通话", "上一通", true, () -> choose(false), () -> choose(true));
        body.addView(switcher, top(host, 4));
        summary = column(host);
        summary.setPadding(dp(host, 18), dp(host, 14), dp(host, 18), dp(host, 15));
        LinearLayout info = row(host);
        direction = text(host, "", 13, muted(host));
        info.addView(direction, flex());
        transport = text(host, "", 12, onContainer(host));
        medium(transport);
        transport.setPadding(dp(host, 10), dp(host, 5), dp(host, 10), dp(host, 5));
        transport.setBackground(shape(host, container(host), 16));
        transport.setMaxWidth(host.getResources().getDisplayMetrics().widthPixels / 3);
        info.addView(transport);
        elapsed = text(host, "", 13, muted(host));
        elapsed.setPaddingRelative(dp(host, 8), 0, 0, 0);
        info.addView(elapsed);
        summary.addView(info);
        headline = text(host, "", 19, textColor(host));
        headline.setTypeface(Typeface.DEFAULT_BOLD);
        headline.setAccessibilityHeading(true);
        headline.setCompoundDrawablePadding(dp(host, 11));
        summary.addView(headline, top(host, 10));
        description = text(host, "", 14, muted(host));
        description.setTextIsSelectable(true);
        summary.addView(description, top(host, 10));
        body.addView(summary, top(host, 12));
        timeline = column(host);
        timeline.setPadding(0, dp(host, 8), 0, dp(host, 8));
        timeline.setBackground(shape(host, surface(host), 24));
        body.addView(timeline, top(host, 13));
        section(body, "更多");
        entry(body, "debug", "调试工具与日志", "", tools);
        render();
        CallDiagnostics.load(host, () -> { if (body.isAttachedToWindow()) render(); });
    }

    private void choose(boolean previous) {
        manualPrevious = previous;
        render();
    }

    private void refresh() {
        refresh.setEnabled(false);
        refresh.setAlpha(.45f);
        CallDiagnostics.refresh(host, () -> {
            if (!body.isAttachedToWindow()) return;
            refresh.setEnabled(true);
            refresh.setAlpha(1f);
            render();
            Toast.makeText(host, "检测已刷新", Toast.LENGTH_SHORT).show();
        });
    }

    void render() {
        List<Snapshot> calls = CallDiagnostics.snapshots();
        Snapshot live = CallDiagnosticFlow.select(calls, false);
        Snapshot previous = CallDiagnosticFlow.select(calls, true);
        // Follow a new call into live view and the same call into history when it ends.
        if (live != null && live.sequence() != lastLive) manualPrevious = null;
        if (live == null && lastLive >= 0 && Boolean.FALSE.equals(manualPrevious)) manualPrevious = null;
        lastLive = live == null ? -1 : live.sequence();
        boolean history = manualPrevious == null ? live == null && previous != null : manualPrevious;
        select(switcher, history ? 1 : 0, true);
        Snapshot call = history ? previous : live;
        if (call == null) {
            displayed = null;
            timeline.removeAllViews();
            timeline.setVisibility(View.GONE);
            transport.setVisibility(View.GONE);
            elapsed.setVisibility(View.GONE);
            description.setVisibility(View.VISIBLE);
            direction.setText(history ? "上一通" : "当前无通话");
            if (history) {
                outcome("暂无上一通流程", State.WAITING);
                description.setText("通话结束后会自动留档，刷新不会改写上一通结果。");
            } else {
                var bridge = ShizukuBridgeManager.get(host);
                // The status tab's poller stops on navigation. Keep the idle report fresh here too.
                if (body.isAttachedToWindow()) bridge.refreshBridgeStatus();
                var health = AgentAudioCompatibility.evaluate(bridge.freshAudioHealthReport(), false);
                outcome(health.title(), switch (health.level()) {
                    case PENDING -> State.WAITING;
                    case OBSERVED -> State.OK;
                    case INCOMPATIBLE -> State.ERROR;
                    case ATTENTION -> State.WARNING;
                });
                String detail = "VoWLAN、VoBLE 和云端通话会自动检测。\n" + health.details();
                if (!detail.contentEquals(description.getText())) description.setText(detail);
            }
            return;
        }
        if (displayed == null || displayed.elapsed() / 1000 != call.elapsed() / 1000)
            elapsed.setText(CallFlowPresentation.duration(call.elapsed()));
        if (displayed != null && displayed.sequence() == call.sequence()
                && displayed.ended() == call.ended() && displayed.transport().equals(call.transport())
                && displayed.nodes().equals(call.nodes())) return;
        displayed = call;
        direction.setText((history ? "上一通" : "") + call.direction() + (history ? " · 已结束" : " · 实时检测"));
        transport.setText(call.transport());
        transport.setVisibility(View.VISIBLE);
        elapsed.setVisibility(View.VISIBLE);
        description.setVisibility(View.GONE);
        var result = CallFlowPresentation.summary(call);
        outcome(result.title(), result.state());
        timeline.setVisibility(View.VISIBLE);
        timeline.removeAllViews();
        for (int i = 0; i < call.nodes().size(); i++) addNode(call, i);
    }

    private int color(State state) {
        return switch (state) {
            case ERROR -> error(host);
            case WARNING -> warning(host);
            case OK -> success(host);
            case RUNNING -> accent(host);
            default -> muted(host);
        };
    }

    private static String symbol(State state) {
        return switch (state) {
            case ERROR -> "error";
            case WARNING -> "warning";
            case OK -> "ok";
            case RUNNING -> "schedule";
            case SKIPPED -> "skip";
            case WAITING -> "wait";
        };
    }

    private void outcome(String title, State state) {
        summary.setBackground(shape(host, state == State.ERROR ? errorSurface(host) : surface(host), 24));
        headline.setText(title);
        headline.setTextColor(state == State.ERROR || state == State.WARNING ? color(state) : textColor(host));
        headline.setCompoundDrawablesRelative(icon(host, symbol(state), color(state), 24), null, null, null);
    }

    private void addNode(Snapshot call, int index) {
        Node node = call.nodes().get(index);
        LinearLayout item = row(host);
        item.setMinimumHeight(dp(host, 50));
        item.setPaddingRelative(dp(host, 15), 0, dp(host, 15), 0);
        boolean fault = node.state() == State.ERROR || node.state() == State.WARNING;
        item.setBackground(ripple(host, node.state() == State.ERROR ? errorSurface(host) : Color.TRANSPARENT, 0));
        LinearLayout rail = column(host);
        rail.setGravity(Gravity.CENTER_HORIZONTAL);
        rail.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);
        for (int side = 0; side < 2; side++) {
            View line = new View(host);
            if (side == 0 ? index > 0 : index < call.nodes().size() - 1) line.setBackgroundColor(line(host));
            rail.addView(line, new LinearLayout.LayoutParams(dp(host, 2), 0, 1));
            if (side == 0) {
                ImageView mark = new ImageView(host);
                mark.setImageDrawable(icon(host, symbol(node.state()), color(node.state()), 20));
                rail.addView(mark, dp(host, 20), dp(host, 24));
            }
        }
        item.addView(rail, dp(host, 20), -1);
        TextView id = text(host, node.id(), 13, fault ? color(node.state()) : muted(host));
        medium(id);
        id.setPaddingRelative(dp(host, 11), 0, dp(host, 14), 0);
        item.addView(id);
        TextView name = text(host, CallFlowPresentation.title(node), 15,
                fault ? color(node.state()) : node.state() == State.SKIPPED ? muted(host) : textColor(host));
        name.setPadding(0, dp(host, 8), 0, dp(host, 8));
        item.addView(name, flex());
        String state = CallFlowPresentation.state(node.state());
        TextView tag = text(host, node.state() == State.OK ? "" : state, 12, color(node.state()));
        tag.setCompoundDrawablesRelative(null, null, icon(host, "next", fault ? color(node.state()) : muted(host), 18), null);
        tag.setCompoundDrawablePadding(dp(host, 10));
        item.addView(tag);
        item.setFocusable(true);
        item.setContentDescription(node.id() + " " + node.title() + "，" + state + "，查看检测证据");
        item.setOnClickListener(v -> showEvidence(call, node));
        timeline.addView(item, -1, -2);
    }

    private void showEvidence(Snapshot call, Node node) {
        close();
        Dialog popup = new Dialog(host);
        sheet = popup;
        popup.requestWindowFeature(Window.FEATURE_NO_TITLE);
        LinearLayout panel = page(host, 20);
        panel.setPadding(dp(host, 20), 0, dp(host, 20), dp(host, 26));
        android.graphics.drawable.GradientDrawable background = shape(host, bg(host), 0);
        float corner = dp(host, 28);
        background.setCornerRadii(new float[]{corner, corner, corner, corner, 0, 0, 0, 0});
        panel.setBackground(background);
        panel.addView(dismissHandle(popup), -1, dp(host, 28));
        LinearLayout row = row(host);
        TextView name = text(host, node.id() + "   " + CallFlowPresentation.title(node), 20, textColor(host));
        name.setTypeface(Typeface.DEFAULT_BOLD);
        name.setAccessibilityHeading(true);
        row.addView(name, flex());
        row.addView(action(host, "close", "关闭", popup::dismiss));
        panel.addView(row);
        TextView facts = text(host, node.evidence(), 15, muted(host));
        facts.setTextIsSelectable(true);
        facts.setLineSpacing(dp(host, 5), 1f);
        panel.addView(facts, top(host, 6));
        if (!node.previousIssue().isBlank() && !node.previousIssue().equals(node.evidence())) {
            TextView old = text(host, "先前异常 · " + node.previousIssue(), 14, muted(host));
            old.setTextIsSelectable(true);
            panel.addView(old, top(host, 12));
        }
        infoRow(panel, "检测结果", CallFlowPresentation.state(node.state()), color(node.state()));
        infoRow(panel, "通话方式", call.transport(), textColor(host));
        infoRow(panel, "通话时长", CallFlowPresentation.duration(call.elapsed()), textColor(host));
        if (node.changedAt() > 0)
            infoRow(panel, "状态变化时间", "+" + CallFlowPresentation.duration(node.changedAt()), textColor(host));
        Node related = CallFlowPresentation.relatedFailure(call, node);
        if (related != null) {
            TextView link = button(host, "查看 N7 上行接收异常", true);
            link.setMinHeight(dp(host, 54));
            link.setOnClickListener(v -> showEvidence(call, related));
            panel.addView(link, top(host, 16));
        }
        popup.setContentView(scroll(host, panel));
        popup.setCanceledOnTouchOutside(true);
        popup.setOnDismissListener(d -> { if (sheet == popup) sheet = null; });
        Window window = popup.getWindow();
        window.setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
        window.setGravity(Gravity.BOTTOM);
        window.setDimAmount(.32f);
        window.setLayout(Math.min(dp(host, 560), host.getResources().getDisplayMetrics().widthPixels), -2);
        popup.show();
    }

    private void infoRow(LinearLayout panel, String label, String value, int tint) {
        LinearLayout detail = row(host);
        detail.setMinimumHeight(dp(host, 46));
        detail.addView(text(host, label, 13, muted(host)), flex());
        TextView result = text(host, value, 15, tint);
        result.setGravity(Gravity.END);
        detail.addView(result, flex());
        panel.addView(detail, -1, -2);
        divider(panel);
    }

    private View dismissHandle(Dialog popup) {
        LinearLayout handle = row(host);
        handle.setGravity(Gravity.CENTER);
        handle.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        View bar = new View(host);
        bar.setBackground(shape(host, outline(host), 2));
        handle.addView(bar, dp(host, 40), dp(host, 4));
        handle.setOnTouchListener(new View.OnTouchListener() {
            float start;
            @Override public boolean onTouch(View view, android.view.MotionEvent event) {
                switch (event.getActionMasked()) {
                    case android.view.MotionEvent.ACTION_DOWN -> {
                        start = event.getRawY();
                        view.getParent().requestDisallowInterceptTouchEvent(true);
                    }
                    case android.view.MotionEvent.ACTION_UP -> {
                        if (event.getRawY() - start > dp(host, 36)) popup.dismiss();
                        view.getParent().requestDisallowInterceptTouchEvent(false);
                    }
                    case android.view.MotionEvent.ACTION_CANCEL ->
                            view.getParent().requestDisallowInterceptTouchEvent(false);
                }
                return true;
            }
        });
        return handle;
    }

    void close() {
        if (sheet != null) sheet.dismiss();
        sheet = null;
    }
}
