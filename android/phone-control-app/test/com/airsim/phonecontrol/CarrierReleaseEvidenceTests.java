package com.airsim.phonecontrol;

import java.util.concurrent.CompletableFuture;
import java.util.concurrent.atomic.AtomicInteger;

public final class CarrierReleaseEvidenceTests {
    private static void check(boolean ok, String message) {
        if (!ok) throw new AssertionError(message);
    }

    public static void main(String[] args) throws Exception {
        long end = 1_798_787_171_791L;
        String line = "       1798787171.681  1365  1384 I AT      : [0] AT< +ESIPCPI: "
                + "1,1,0,7,0,\"redacted Insufficient Bearer Resource\" (RIL_URC_READER)";
        check(CarrierReleaseEvidence.matches(line, 0, end), "Redmi pre-510 release");
        check(!CarrierReleaseEvidence.matches(line, 1, end), "other SIM");
        check(!CarrierReleaseEvidence.matches(line, 0, end + 1600), "previous call");
        check(!CarrierReleaseEvidence.matches(line, 0, end - 200), "next call");
        check(!CarrierReleaseEvidence.matches(line.replace(",7,", ",3,"), 0, end), "not a release");
        check(!CarrierReleaseEvidence.matches(line.replace("I AT", "I other"), 0, end), "wrong source");
        check(!CarrierReleaseEvidence.matches(line.replace("Insufficient Bearer Resource", "NORMAL"), 0, end), "ordinary release");
        check(!CarrierReleaseEvidence.explicit("510 REMOTE / NORMAL") && !CarrierReleaseEvidence.explicit(null),
                "remote hangup alone is not a failure");
        check(CarrierReleaseEvidence.explicit("INSUFFICIENT BEARER RESOURCE"), "Telecom explicit reason");
        var scope = new CarrierReleaseEvidence.Scope();
        scope.observe("a", 1, false);
        check(scope.take("a", "outgoing", true, 1) == null, "unowned or not connected");
        scope.activeSlot("a", 1);
        scope.observe("a", 1, true);
        scope.observe("a", 1, false);
        check(scope.take("b", "outgoing", true, 1) == null && scope.take("a", "outgoing", true, -1) == 1,
                "keep original ID and SIM through PCM teardown even if Telecom clears the final account");
        check(scope.take("a", "outgoing", true, 1) == null, "removal after state change is a duplicate");
        scope.observe("a", 1, true);
        check(scope.take("a", "outgoing", false, 1) == null, "local hangup");
        scope.observe("a", 1, true);
        check(scope.take("a", "incoming", true, 1) == null, "not an outbound call");
        scope.observe("a", 1, true);
        check(scope.take("a", "outgoing", true, 0) == null, "conflicting terminal SIM");
        scope.observe("a", 1, true);
        scope.observe(null, 2, false);
        scope.observe("a", 1, true);
        check(scope.take("a", "outgoing", true, 1) == null, "overlap even if the other call already ended");
        scope.observe(null, 0, false);
        scope.observe("c", 1, true);
        check(scope.take("c", "outgoing", true, -1) == -1, "no slot inherited from the previous call");
        var count = new AtomicInteger();
        java.util.function.BooleanSupplier read = () -> count.incrementAndGet() == 1;
        check(CarrierReleaseEvidence.confirmed(CarrierReleaseEvidence.probe(true, -1, 0, end, "", read)), "explicit cause wins");
        check(CarrierReleaseEvidence.probe(false, -1, end-21053, end, "mt6768", read) == null, "unknown SIM");
        check(CarrierReleaseEvidence.probe(false, 0, end-21053, end, "qcom", read) == null, "other modem");
        check(CarrierReleaseEvidence.probe(false, 0, end-1000, end, "mt6768", read) == null, "window overlaps prior call");
        check(count.get() == 0, "no privileged query on excluded paths");
        check(CarrierReleaseEvidence.confirmed(CarrierReleaseEvidence.probe(false, 0, end-21053, end, "mt6768", read)),
                "bounded privileged lookup for connected Redmi call");
        check(!CarrierReleaseEvidence.confirmed(CompletableFuture.failedFuture(new Exception())), "bridge unavailable");
        var stalled = new CompletableFuture<Boolean>();
        check(!CarrierReleaseEvidence.confirmed(stalled) && !stalled.complete(true), "late result discarded");

        var flow = new CallDiagnosticFlow(message -> {});
        flow.state("a","outgoing","active",100);
        check(!flow.bearerReleased("a"), "no premature closure");
        flow.state("a","outgoing","ended",21153);
        flow.state("b","outgoing","active",21200);
        check(flow.bearerReleased("a") && !flow.bearerReleased("a"), "one warning for original call only");
        flow.state("a","outgoing","ended",21300);
        var snapshots = flow.snapshots(21400);
        check(!snapshots.get(0).ended() && snapshots.get(1).nodes().get(8).state() == CallDiagnosticFlow.State.WARNING,
                "do not change next call or replace warning");
        var restored = new CallDiagnosticFlow(message -> {});
        restored.restore(flow.history(21500));
        check(restored.export(21600).contains("运营商语音资源不足") && restored.export(21600).contains("21 秒"), "N9 survives export");
        System.out.println("CarrierReleaseEvidenceTests passed");
    }
}
