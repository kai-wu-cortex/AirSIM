package com.airsim.phonecontrol;

import com.airsim.phonecontrol.CallDiagnosticFlow.Node;
import com.airsim.phonecontrol.CallDiagnosticFlow.Snapshot;
import com.airsim.phonecontrol.CallDiagnosticFlow.State;
import java.util.ArrayList;
import java.util.List;

public final class PhoneOverviewTests {
    private static int checks;
    private static void check(boolean value, String why) {
        if (!value) throw new AssertionError(why);
        checks++;
    }

    private static Snapshot call(long seq, boolean ended, State rx, State tx) {
        List<Node> nodes = new ArrayList<>();
        for (int i = 1; i <= 9; i++) {
            State state = i == 7 ? rx : i == 8 ? tx : State.OK;
            nodes.add(new Node("N" + i, "node" + i, state, "evidence" + i, "", 2000));
        }
        return new Snapshot(seq, "呼出", ended ? "ended" : "active", ended, 136000, "VoWLAN", seq, nodes);
    }

    public static void main(String[] args) {
        var good = call(1, true, State.OK, State.OK);
        var bad = call(2, true, State.ERROR, State.SKIPPED);
        var live = call(3, false, State.OK, State.RUNNING);
        check(CallFlowPresentation.latest(List.of()) == null, "empty is not a sample call");
        check(CallFlowPresentation.latest(List.of(bad, good)) == bad, "latest by completion, not display order");
        check(CallFlowPresentation.latest(List.of(bad, good, live)) == live, "prefer active call");
        check(CallFlowPresentation.summary(null).state() == State.WAITING, "no false success at startup");
        check(CallFlowPresentation.summary(good).title().equals("9 项检测通过"), "all nine passed");
        check(CallFlowPresentation.summary(live).state() == State.RUNNING, "live result stays provisional");
        check(CallFlowPresentation.summary(bad).title().equals("N7 上行接收异常"), "identify direction and point");
        check(CallFlowPresentation.relatedFailure(bad, bad.nodes().get(7)) == bad.nodes().get(6),
                "N8 skip links to N7 from the same call");
        check(CallFlowPresentation.relatedFailure(good, good.nodes().get(7)) == null, "no invented N7 issue");
        var warning = call(4, true, State.ERROR, State.WARNING);
        check(CallFlowPresentation.relatedFailure(warning, warning.nodes().get(7)) == warning.nodes().get(6),
                "a blocked N8 may have recorded a warning, preserve that evidence and offer N7");
        check(CallFlowPresentation.relatedFailure(bad, bad.nodes().get(4)) == null, "do not blame N7 for downlink");
        check(CallFlowPresentation.summary(call(4, true, State.WARNING, State.ERROR)).title().startsWith("N8"),
                "error outranks earlier warning");
        check(CallFlowPresentation.summary(call(5, true, State.WARNING, State.OK)).state() == State.WARNING, "warning");
        check(CallFlowPresentation.summary(call(6, true, State.OK, State.SKIPPED)).state() == State.SKIPPED, "skip");
        check(CallFlowPresentation.summary(call(7, true, State.OK, State.WAITING)).state() == State.WAITING,
                "pending stays unknown after end");
        check(CallFlowPresentation.duration(136999).equals("02:16"), "timestamp");
        check(CallFlowPresentation.duration(6000000).equals("100:00"), "long call");
        check(CallFlowPresentation.duration(-1).equals("00:00"), "clock reset");

        check(HostStatusPresentation.connection(false, false, false, false, false, false, "").needsPairing(),
                "first run pairing action");
        check(HostStatusPresentation.connection(true, false, false, false, false, false, "").heading().equals("已配对"),
                "pairing does not imply online");
        check(HostStatusPresentation.connection(true, true, false, false, true, false, "").heading().equals("已就绪"),
                "LAN ready is not an active route");
        check(HostStatusPresentation.connection(true, true, false, false, true, false, "云端").transport().equals("云端"),
                "live media overrides available LAN");
        check(HostStatusPresentation.connection(true, true, true, true, false, false, "未建立远端媒体")
                .transport().equals("VoBLE"), "BLE authenticated");
        check(HostStatusPresentation.connection(false, false, false, true, false, false, "").heading().equals("已配对"),
                "stored BLE credential is not active");
        check(HostStatusPresentation.relay(false, false, false, false, false).equals("待检测"), "no result yet");
        check(HostStatusPresentation.relay(true, false, false, false, false).equals("已关闭"), "disabled");
        check(HostStatusPresentation.relay(true, true, false, false, false).equals("未配置"), "incomplete");
        check(HostStatusPresentation.relay(true, true, true, false, true).equals("自建"), "private relay");
        check(HostStatusPresentation.relay(true, true, true, true, true).equals("需检查"), "error outranks configured");
        check(HostStatusPresentation.relay(false, false, false, true, false).equals("需检查"), "read failed");
        System.out.println("Phone overview checks passed: " + checks);
    }
}
