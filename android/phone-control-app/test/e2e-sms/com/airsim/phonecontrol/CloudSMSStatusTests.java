package com.airsim.phonecontrol;

import java.util.ArrayList;
import java.util.List;
import java.util.Set;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import com.airsim.phonecontrol.StandaloneRelayClient.Response;

import static com.airsim.phonecontrol.CloudSMSStatus.Result.*;

/** Real response decoding, uploader cooldown and ledger callbacks, with no network or SMS data. */
public final class CloudSMSStatusTests {
    private static final Response PUSH = new Response(202, "{\"pushed\":true}", 0);
    private static final Response REPEAT = new Response(202, "{\"duplicate\":true}", 0);
    private static final Response FAILURE = new Response(502, "{\"error\":\"APNs delivery failed\"}", 20_000);
    private static int cases;

    private final CloudSMSUploader uploader = new CloudSMSUploader(() -> 0);
    private final RelayEgressGate gate = new RelayEgressGate(false);
    private final RelayCommandRetryState transport = new RelayCommandRetryState();
    private final long epoch = transport.configure("initial");
    private final RelayEgressGate.Generation generation = gate.generation();
    private final CloudSMSStatus status = CloudSMSStatus.forConnection(null, epoch, generation);
    private final List<String> sent = new ArrayList<>(), settled = new ArrayList<>(), rejected = new ArrayList<>();

    private void flush(long now, CloudSMSStatus.Request request, String... ids) throws Exception {
        uploader.flush(List.of(ids), status.observe(Set.of(ids), id -> {
            sent.add(id);
            return request.post(id);
        }), new CloudSMSUploader.Ledger() {
            public void settled(String id) { settled.add(id); status.settled(id); }
            public void rejected(String id) { rejected.add(id); status.rejected(id); }
        }, (error, verdict, attempt, pause) -> {
            if (verdict != CloudSMSUploader.Verdict.DROP) status.retrying(error);
        }, () -> now, () -> transport.isCurrent(epoch) && generation.isCurrent(), true);
    }

    private void expect(CloudSMSStatus.Result result, int retrying) {
        equal(new CloudSMSStatus.Summary(result, retrying), status.summary());
    }

    private static void equal(Object expected, Object actual) {
        if (!expected.equals(actual)) throw new AssertionError(expected + " != " + actual);
    }

    private void recovery() throws Exception {
        flush(0, id -> FAILURE, "older", "newer");
        expect(PUSH_FAILED, 1);
        flush(19_999, id -> PUSH, "older", "newer");
        equal(List.of("older"), sent); // Retry-After still applies to the whole queue.
        flush(20_000, id -> {
            if (id.equals("older")) {
                equal(List.of("newer"), settled);
                expect(PUSH_FAILED, 1);
            }
            return PUSH;
        }, "older", "newer");
        equal(List.of("older", "newer", "older"), sent);
        equal(List.of("newer", "older"), settled);
        expect(RECOVERED, 0);
        cases++;
    }

    private void accepted(Response response, CloudSMSStatus.Result result) throws Exception {
        flush(0, id -> response, "one");
        equal(List.of("one"), sent);
        equal(sent, settled);
        expect(result, 0);
        cases++;
    }

    private void ambiguousFailure() throws Exception {
        flush(0, id -> new Response(502, "{\"error\":\"fixture\"}", 0), "one");
        expect(RETRYING, 1);
        equal(false, status.summary().description().contains("fixture"));
        flush(15_000, id -> REPEAT, "one");
        expect(DUPLICATE, 0);
        equal(List.of("one"), settled);
        cases++;
    }

    private void retryResponse(int code, String body, CloudSMSStatus.Result expected) throws Exception {
        flush(0, id -> new Response(code, body, 0), "one");
        expect(expected, 1);
        equal(false, status.summary().description().contains("fixture"));
        equal(List.of(), settled);
        equal(List.of(), rejected);
        cases++;
    }

    private void malformed() throws Exception {
        flush(0, id -> new Response(202, "not-json", 0), "one");
        expect(RETRYING, 1);
        equal(List.of(), settled);
        flush(4_999, id -> PUSH, "one");
        equal(List.of("one"), sent);
        flush(5_000, id -> new Response(200, "{}", 0), "one");
        equal(List.of("one"), settled);
        expect(UNCONFIRMED, 0);
        cases++;
    }

    private void rejection() throws Exception {
        flush(0, id -> new Response(400, "{\"error\":\"invalid incoming SMS\"}", 0), "one");
        expect(RETRYING, 1); // Older Relay without encrypted SMS support.
        flush(5_000, id -> new Response(400, "{\"error\":\"invalid encrypted SMS\"}", 0), "one");
        equal(List.of("one"), rejected);
        equal(List.of(), settled);
        expect(REJECTED, 0);
        cases++;
    }

    private void eviction() throws Exception {
        flush(0, id -> FAILURE, "one");
        flush(20_000, id -> new Response(503, "", 0), "one", "two");
        expect(PUSH_FAILED, 2);
        flush(20_001, id -> PUSH, "two");
        expect(RETRYING, 1);
        flush(20_002, id -> PUSH);
        expect(NONE, 0);
        cases++;
    }

    private void disconnect() throws Exception {
        flush(0, id -> PUSH, "one");
        expect(PUSHED, 0);
        equal(status, CloudSMSStatus.forConnection(status, epoch, gate.generation()));
        gate.disableAndDrain(0);
        expect(NONE, 0);
        gate.enableAfterRestore();
        expect(NONE, 0);
        equal(CloudSMSStatus.Summary.EMPTY, CloudSMSStatus.forConnection(status, epoch, gate.generation()).summary());
        cases++;
    }

    private void reconfigureInFlight() throws Exception {
        flush(0, id -> FAILURE, "one");
        var started = new CountDownLatch(1);
        var release = new CountDownLatch(1);
        var upload = new FutureTask<Void>(() -> {
            flush(20_000, id -> {
                started.countDown();
                if (!release.await(5, TimeUnit.SECONDS)) throw new AssertionError("timeout");
                return PUSH;
            }, "one");
            return null;
        });
        new Thread(upload).start();
        equal(true, started.await(5, TimeUnit.SECONDS));
        expect(PUSH_FAILED, 1); // Reading from the UI does not wait for the POST.
        transport.configure(null);
        long next = transport.configure("replacement");
        var replacement = CloudSMSStatus.forConnection(status, next, gate.generation());
        release.countDown();
        upload.get(5, TimeUnit.SECONDS);
        equal(List.of(), settled);
        expect(PUSH_FAILED, 1);
        equal(CloudSMSStatus.Summary.EMPTY, replacement.summary());
        cases++;
    }

    public static void main(String[] args) throws Exception {
        new CloudSMSStatusTests().recovery();
        new CloudSMSStatusTests().accepted(PUSH, PUSHED);
        new CloudSMSStatusTests().accepted(REPEAT, DUPLICATE);
        for (var response : List.of(new Response(204, "", 0), new Response(202, "{}", 0),
                new Response(200, PUSH.body(), 0), new Response(202, "{\"pushed\":\"true\"}", 0),
                new Response(202, "{\"pushed\":true,\"duplicate\":true}", 0))) {
            new CloudSMSStatusTests().accepted(response, UNCONFIRMED);
        }
        new CloudSMSStatusTests().ambiguousFailure();
        new CloudSMSStatusTests().retryResponse(502,
                "{\n  \"trace\": \"fixture\",\n  \"error\": \"APNs delivery failed\"\n}", PUSH_FAILED);
        new CloudSMSStatusTests().retryResponse(502, "<html>APNs delivery failed</html>", RETRYING);
        new CloudSMSStatusTests().retryResponse(502, "{\"message\":\"APNs delivery failed\"}", RETRYING);
        new CloudSMSStatusTests().retryResponse(503, FAILURE.body(), RETRYING);
        new CloudSMSStatusTests().malformed();
        new CloudSMSStatusTests().rejection();
        new CloudSMSStatusTests().eviction();
        new CloudSMSStatusTests().disconnect();
        new CloudSMSStatusTests().reconfigureInFlight();
        System.out.println("Cloud SMS status tests passed: " + cases + " cases");
    }
}
