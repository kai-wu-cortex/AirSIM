package com.airsim.phonecontrol;

import android.content.Context;
import android.system.Os;
import android.system.OsConstants;
import android.telephony.SubscriptionManager;
import org.json.JSONArray;
import org.json.JSONObject;
import java.security.MessageDigest;
import java.time.Instant;
import java.util.function.BooleanSupplier;
import static com.airsim.phonecontrol.SMSJournal.Outcome;

/** Authorization and platform handoff shared by Standalone command transports. */
public final class StandaloneSMSOut {
    private StandaloneSMSOut() {}

    private static SMSJournal journal(Context context) {
        return new SMSJournal(context.getNoBackupFilesDir(), dir -> {
            var fd = Os.open(dir.getAbsolutePath(), OsConstants.O_RDONLY, 0);
            try { Os.fsync(fd); } finally { Os.close(fd); }
        });
    }

    // One active authorization, written only inside the local pairing claim.
    // Neither a restored registration nor an old inbound-only key grants send access.
    private static String marker(JSONObject registration, byte[] root) throws Exception {
        String secret = registration.getString("device_secret");
        if (secret.length() < 16 || secret.length() > 512) throw new SecurityException();
        return PairingCrypto.base64URL(SealedSMS.hash(SealedSMS.join(root,
                SealedSMS.hash(secret.getBytes(java.nio.charset.StandardCharsets.UTF_8)))));
    }

    static void revoke(Context context) {
        if (!context.getSharedPreferences("sms_out", Context.MODE_PRIVATE).edit().remove("pair").commit())
            throw new IllegalStateException("SMS authorization could not be removed");
    }

    static void authorize(Context context, JSONObject registration, byte[] key, String encoded) throws Exception {
        byte[] root = SealedSMS.join(key, PairingCrypto.decodeBase64URL(encoded));
        try {
            var edit = context.getSharedPreferences("sms_out", Context.MODE_PRIVATE).edit();
            // Legacy credentials of other sizes can still receive encrypted messages.
            if (root.length == 64) edit.putString("pair", marker(registration, root));
            else edit.remove("pair");
            if (!edit.commit()) throw new SecurityException();
        } finally { java.util.Arrays.fill(root, (byte) 0); }
    }

    private static SealedSMS.Binding binding(Context context, JSONObject registration) throws Exception {
        String agent = AndroidAgentIdentity.agentID(context);
        if (!agent.equals(registration.getString("android_agent_id")) || !registration.optBoolean("cloud_enabled", true)
                || !registration.getString("relay_url").startsWith("https://")) throw new SecurityException();
        byte[] key = E2EKeyStore.forRegistration(context, registration);
        if (key == null || key.length != 32) throw new SecurityException();
        String expected = context.getSharedPreferences("sms_out", Context.MODE_PRIVATE).getString("pair", "");
        for (var peer : VoWLANPairingStore.records(context)) {
            byte[] root = SealedSMS.join(key, peer.secretCopy());
            if (root.length == 64 && expected.equals(marker(registration, root)))
                return new SealedSMS.Binding(registration.getString("device_id"), agent, root);
            java.util.Arrays.fill(root, (byte) 0);
        }
        throw new SecurityException();
    }

    static void heartbeat(Context context, JSONObject registration, JSONObject heartbeat) {
        try (var binding = binding(context, registration)) {
            heartbeat.put("sms_out_v1", new SealedSMS(binding).roster(heartbeat.getJSONArray("sim_slots")));
        } catch (Exception unavailable) {
            // Existing call metadata is independent. No authenticated roster, no cloud SMS.
        }
    }

    private static SealedSMS.Binding currentBinding(Context context) throws Exception {
        return binding(context, new StandaloneAgentStore(context).registration());
    }

    interface Progress { void report(JSONObject value) throws Exception; }

    static JSONObject cloud(Context context, JSONObject command, BooleanSupplier current, Progress progress) throws Exception {
        try (var binding = currentBinding(context)) {
            return new SealedSMS(binding).execute(command, journal(context), new SealedSMS.Endpoint() {
                public boolean current() {
                    if (!current.getAsBoolean()) return false;
                    try (var active = currentBinding(context)) {
                        return active.agent().equals(binding.agent()) && active.device().equals(binding.device())
                                && MessageDigest.isEqual(active.root(), binding.root());
                    } catch (Exception revoked) { return false; }
                }
                public JSONArray slots() { return SimSlotJson.slots(context); }
                public void progress(JSONObject value) throws Exception {
                    if (current()) progress.report(value);
                }
                public Outcome send(AgentCommand sms, SealedSMS.Line line, long issued, Runnable submitted) {
                    return boundSend(context, sms, line, issued, this::current, submitted);
                }
            });
        } catch (Exception rejected) {
            // Do not echo exception text, decrypted JSON, or framework errors over HTTP/WSS.
            return new JSONObject().put("command_id", command.optString("command_id"))
                    .put("status", "failed").put("error", "sms_rejected");
        }
    }

    private static Outcome boundSend(Context context, AgentCommand sms, SealedSMS.Line line,
                                     long issued, BooleanSupplier current, Runnable submitted) {
        var attempted = new java.util.concurrent.atomic.AtomicBoolean();
        var result = SMSCommandExecutor.executeBound(context, sms, line.subscription(), send -> {
            // Serialize revocation with handoff only, never hold the pairing lock waiting for callbacks.
            synchronized (VoWLANPairingStore.class) {
                var subscriptions = context.getSystemService(SubscriptionManager.class);
                var info = subscriptions == null ? null : subscriptions.getActiveSubscriptionInfo(line.subscription());
                if (info == null || info.getSubscriptionId() != line.subscription()
                        || info.getSimSlotIndex() != line.slot() || !line.matches(SimSlotJson.slots(context))
                        || !current.getAsBoolean() || !SMSJournal.fresh(issued, Instant.now().getEpochSecond()))
                    return false;
                attempted.set(true);
                send.run();
            }
            submitted.run();
            return true;
        });
        if (result.success()) return new Outcome("sent", result.segments());
        String error = result.error();
        // Only pre-handoff errors may release the client's retry protection.
        if (attempted.get()) return error.startsWith("系统短信发送失败")
                ? new Outcome("failed", 0) : Outcome.unknown();
        if (error.contains("权限")) return new Outcome("permission", 0);
        if (error.equals("sms_line_changed")) return new Outcome("line", 0);
        if (error.contains("不支持系统短信") || error.contains("服务不可用") || error.contains("分段失败"))
            return new Outcome("unavailable", 0);
        return Outcome.unknown();
    }

    /** Only called after VoBLE authentication. Preserve its separate control request ID. */
    public static String bluetooth(Context context, JSONObject body) throws Exception {
        JSONObject input = new JSONObject().put("request_id", body.getString("sms_request_id"))
                .put("phone", body.getString("number")).put("message", body.getString("message"))
                .put("sim_account", body.optString("sim_account")).put("time", body.getLong("timestamp_ms") / 1000);
        if (body.has("slot") || body.has("subscription"))
            input.put("slot", body.getInt("slot")).put("subscription", body.getInt("subscription"));
        var result = local(context, input);
        return result.success() ? "ok:" + result.segments() : "error:" + result.error();
    }

    static AgentCommandDispatcher.Result local(Context context, JSONObject input) {
        try {
            String id = input.getString("request_id");
            AgentCommand sms = new AgentCommand(id, "send_sms", "", input.getString("phone"),
                    input.getString("message"), input.optString("sim_account"));
            long issued = input.getLong("time");
            // Direct requests have passed VoWLAN or VoBLE authentication. Never share a cached
            // outcome across different intents or between a local and a cloud envelope.
            String digest = "lan:" + PairingCrypto.base64URL(SealedSMS.hash(
                    input.toString().getBytes(java.nio.charset.StandardCharsets.UTF_8)));
            Outcome result = journal(context).once(id, digest, issued, () -> {
                if (input.has("slot") || input.has("subscription")) {
                    var line = new SealedSMS.Line(sms.simAccount, input.optInt("slot", -1), input.optInt("subscription", -1));
                    if (!line.matches(SimSlotJson.slots(context))) return new Outcome("line", 0);
                    return boundSend(context, sms, line, issued, () -> true, () -> {});
                }
                var legacy = SMSCommandExecutor.execute(context, sms);
                return legacy.success() ? new Outcome("sent", legacy.segments()) : Outcome.unknown();
            });
            if ("sent".equals(result.code())) return AgentCommandDispatcher.Result.success(result.segments());
            if ("line".equals(result.code())) return AgentCommandDispatcher.Result.failure("发送线路已变化，请重新选择");
            if ("permission".equals(result.code())) return AgentCommandDispatcher.Result.failure("请在安卓允许短信权限");
        } catch (Exception invalid) { /* fail closed */ }
        return AgentCommandDispatcher.Result.failure("短信发送结果尚未确认，请先核实，勿重复发送");
    }
}
