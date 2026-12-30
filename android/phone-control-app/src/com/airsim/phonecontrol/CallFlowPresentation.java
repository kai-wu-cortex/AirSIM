package com.airsim.phonecontrol;

import java.util.List;
import java.util.Locale;

import com.airsim.phonecontrol.CallDiagnosticFlow.Node;
import com.airsim.phonecontrol.CallDiagnosticFlow.Snapshot;
import com.airsim.phonecontrol.CallDiagnosticFlow.State;

/** Maps recorded evidence into labels. Never infer success from an ended call or a running service. */
final class CallFlowPresentation {
    private CallFlowPresentation() {}

    record Result(String title, String compact, State state) {}

    static String title(Node node) {
        return switch (node.id()) {
            case "N4" -> "媒体握手";
            case "N5" -> "下行采集";
            case "N6" -> "下行发送";
            case "N7" -> "上行接收";
            case "N8" -> "上行注入";
            default -> node.title();
        };
    }

    static String state(State state) {
        return switch (state) {
            case WAITING -> "待检测";
            case RUNNING -> "检测中";
            case OK -> "通过";
            case WARNING -> "需关注";
            case ERROR -> "异常";
            case SKIPPED -> "未执行";
        };
    }

    static String duration(long elapsed) {
        long seconds = Math.max(0, elapsed / 1000);
        return String.format(Locale.ROOT, "%02d:%02d", seconds / 60, seconds % 60);
    }

    static Snapshot latest(List<Snapshot> calls) {
        Snapshot live = CallDiagnosticFlow.select(calls, false);
        return live != null ? live : CallDiagnosticFlow.select(calls, true);
    }

    static Result summary(Snapshot call) {
        if (call == null) return new Result("当前无通话", "暂无记录", State.WAITING);
        Node issue = null;
        int passed = 0;
        int skipped = 0;
        for (Node node : call.nodes()) {
            if (node.state() == State.ERROR) {
                issue = node;
                break;
            }
            if (node.state() == State.WARNING && issue == null) issue = node;
            if (node.state() == State.OK) passed++;
            if (node.state() == State.SKIPPED) skipped++;
        }
        if (issue != null) {
            String label = issue.id() + " " + title(issue) + state(issue.state());
            return new Result(label, label, issue.state());
        }
        if (!call.ended()) return new Result(passed + " 项通过 · 检测中", "正在检测", State.RUNNING);
        if (passed == 9 && call.nodes().size() == 9) return new Result("9 项检测通过", "上次通话正常", State.OK);
        int pending = call.nodes().size() - passed - skipped;
        String detail = passed + " 项通过" + (skipped > 0 ? " · " + skipped + " 项未执行" : "")
                + (pending > 0 ? " · " + pending + " 项无结果" : "");
        return new Result(detail, "上次 " + passed + " 项通过", skipped > 0 ? State.SKIPPED : State.WAITING);
    }

    static Node relatedFailure(Snapshot call, Node node) {
        if (!"N8".equals(node.id())) return null;
        if (node.state() != State.SKIPPED && node.state() != State.WARNING) return null;
        for (Node candidate : call.nodes()) {
            if ("N7".equals(candidate.id()) && candidate.state() == State.ERROR) return candidate;
        }
        return null;
    }
}
