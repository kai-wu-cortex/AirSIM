package com.airsim.phonecontrol;

import java.util.HashMap;
import java.util.Map;
import java.util.Set;
import org.json.JSONException;
import org.json.JSONObject;

/** One SMS transport lifetime. Only the serial uploader writes, the UI reads an immutable summary. */
final class CloudSMSStatus {
    enum Result {
        NONE, RETRYING, PUSH_FAILED, PUSHED, RECOVERED, DUPLICATE, UNCONFIRMED, REJECTED
    }

    record Summary(Result result, int retrying) {
        static final Summary EMPTY = new Summary(Result.NONE, 0);

        String description() {
            return switch (result) {
                case NONE -> "暂无上传记录";
                case RETRYING -> retrying + " 条待重试";
                case PUSH_FAILED -> retrying + " 条待重试 · Relay 报告 APNs 推送失败";
                case PUSHED -> "最近一次 · APNs 已接受";
                case RECOVERED -> "重试成功 · APNs 已接受";
                case DUPLICATE -> "最近一次 · Relay 确认重复，未再次推送";
                case UNCONFIRMED -> "上传成功 · 推送结果未知";
                case REJECTED -> "Relay 已拒绝 · 该条不再重试";
            };
        }
    }

    interface Request { StandaloneRelayClient.Response post(String id) throws Exception; }

    private final long epoch;
    private final RelayEgressGate.Generation generation;
    private final Map<String, Result> failures = new HashMap<>();
    private volatile Summary summary = Summary.EMPTY;
    private String attempting;
    private Result receipt;

    private CloudSMSStatus(long epoch, RelayEgressGate.Generation generation) {
        this.epoch = epoch;
        this.generation = generation;
    }

    static CloudSMSStatus forConnection(CloudSMSStatus previous, long epoch, RelayEgressGate.Generation generation) {
        if (!generation.isCurrent()) return null;
        return previous != null && previous.epoch == epoch && previous.generation.isCurrent()
                ? previous : new CloudSMSStatus(epoch, generation);
    }

    Summary summary() { return generation.isCurrent() ? summary : Summary.EMPTY; }

    CloudSMSUploader.Sender observe(Set<String> pending, Request request) {
        // Keep at most the store's pending set. Eviction is not a successful retry.
        if (failures.keySet().retainAll(pending)) publish(Result.NONE);
        return id -> {
            attempting = id;
            var response = request.post(id);
            // Same success and exception paths as postJSON, including blank and malformed bodies.
            JSONObject body = response.json();
            receipt = classify(response.status(), body);
        };
    }

    private static Result classify(int status, JSONObject body) {
        if (status != 202 || body.has("error")) return Result.UNCONFIRMED;
        Object pushed = body.opt("pushed"), duplicate = body.opt("duplicate");
        if (Boolean.TRUE.equals(pushed) && (duplicate == null || Boolean.FALSE.equals(duplicate))) return Result.PUSHED;
        if (Boolean.TRUE.equals(duplicate) && (pushed == null || Boolean.FALSE.equals(pushed))) return Result.DUPLICATE;
        return Result.UNCONFIRMED;
    }

    // Only the uploader decides which callback runs, after its cancellation checks.
    Result settled(String id) {
        boolean retried = failures.remove(id) != null;
        Result result = retried && receipt == Result.PUSHED ? Result.RECOVERED : receipt;
        publish(result);
        return result;
    }

    void rejected(String id) {
        failures.remove(id);
        publish(Result.REJECTED);
    }

    Result retrying(Throwable error) {
        Result failure = isPushFailure(error) ? Result.PUSH_FAILED : Result.RETRYING;
        failures.put(attempting, failure);
        publish(failure);
        return failure;
    }

    private static boolean isPushFailure(Throwable error) {
        if (!(error instanceof RelayHTTPException http) || http.statusCode() != 502) return false;
        try {
            return "APNs delivery failed".equals(new JSONObject(http.detailBody()).opt("error"));
        } catch (JSONException ignored) {
            // A gateway can return HTML or a blank body. Leave the retry decision to the uploader.
            return false;
        }
    }

    private void publish(Result latest) {
        // Never let a newer SMS hide a retry. New messages are normally attempted first.
        Result visible = failures.isEmpty() ? latest
                : failures.containsValue(Result.PUSH_FAILED) ? Result.PUSH_FAILED : Result.RETRYING;
        summary = new Summary(visible, failures.size());
        attempting = null;
    }
}
