package com.airsim.phonecontrol;

import android.content.Context;
import android.telephony.SmsManager;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.File;

import java.util.Base64;
import java.util.concurrent.Executors;

/** Only compiled on the desktop JVM. No sockets, Android runtime or actual SIM. */
public class Fixture {
    static JSONObject input;
    static String mode;
    static JSONArray slots;
    static JSONObject registration;
    static int reads;
    public static void main(String[] args) throws Exception {
        input = new JSONObject(new String(System.in.readAllBytes(), java.nio.charset.StandardCharsets.UTF_8));
        mode = input.getString("mode");
        slots = input.getJSONArray("slots");
        registration = input.getJSONObject("registration");
        Context app = new Context(new File(args[0]));
        SmsManager.mode = mode;
        registration.put("android_agent_id", registration.getString("agent"))
                .put("device_secret", "synthetic-credential");
        byte[] root = Base64.getDecoder().decode(input.getString("root"));
        byte[] key = java.util.Arrays.copyOf(root, 32);
        String local = PairingCrypto.base64URL(java.util.Arrays.copyOfRange(root, 32, 64));
        String device = registration.getString("device_id"), relay = registration.getString("relay_url");
        VoWLANPairingStore.saveEncoded(app, local);
        E2EKeyStore.save(app, device, relay, key);
        if (!"unverified".equals(mode)) StandaloneSMSOut.authorize(app, registration, key, local);
        if ("replaced".equals(mode)) StandaloneSMSOut.revoke(app);
        if ("missing".equals(mode)) E2EKeyStore.remove(app, device, relay);
        if ("cleared".equals(mode)) VoWLANPairingStore.clear(app);
        if ("credentials".equals(mode)) registration.put("device_secret", "other-synthetic-credential");
        if ("localOnly".equals(mode)) registration.put("local_mode", true);
        JSONArray progress = new JSONArray();
        if (!"blocked".equals(mode)) RelayEgressGate.shared.enableAfterRestore();
        var gateway = StandaloneAgentGateway.get(app);
        var command = input.optJSONObject("command");
        JSONObject response;
        if ("roster".equals(mode)) {
            response = new JSONObject().put("agent_id", registration.getString("agent"))
                    .put("sim_slots", slots);
            StandaloneSMSOut.heartbeat(app, registration, response);
        } else if ("local".equals(mode)) {
            var result = gateway.forward("POST", "/api/sms/send", command.toString());
            response = new JSONObject(result.payload()).put("http", result.status());
        } else if ("bluetooth".equals(mode)) {
            response = new JSONObject().put("reply", StandaloneSMSOut.bluetooth(app, command));
        } else if ("media".equals(mode)) {
            response = gateway.executeCloudCommand(new JSONObject().put("command_id", command.getString("command_id"))
                    .put("type", "call_control").put("action", "send_sms"));
        } else if ("race".equals(mode)) {
            var pool = Executors.newFixedThreadPool(8);
            try {
                var futures = new java.util.ArrayList<java.util.concurrent.Future<JSONObject>>();
                for (int i=0; i<8; i++) futures.add(pool.submit(() -> gateway.executeCloudCommand(command)));
                response = futures.get(0).get();
                for (var future : futures)
                    if (!future.get().has("result")) throw new AssertionError("replay lost receipt");
            } finally { pool.shutdownNow(); }
        } else {
            response = gateway.executeCloudCommand(command, () -> {
                if ("revokeLate".equals(mode) && ++reads > 2) VoWLANPairingStore.clear(app);
                return !"revoked".equals(mode);
            }, progress::put);
        }
        System.out.print(new JSONObject().put("response", response).put("progress", progress).put("log", BridgeLog.read())
                .put("calls", SmsManager.calls));
    }
}

// Replace Android registration and Telecom inventory. Use real pairing stores. All command
// parsing, routing, AEAD, journaling, permission checks and submission code is production.
class StandaloneAgentStore {
    StandaloneAgentStore(Context app) {}
    JSONObject registration() { return Fixture.registration; }
}
class StandaloneSMSStore { StandaloneSMSStore(Context app) {} }
class AndroidAgentIdentity {
    static String agentID(Context app) { return Fixture.registration.getString("agent"); }
}
class SimSlotJson {
    static JSONArray slots(Context app) { return Fixture.slots; }
}
class DefaultCallAccount {
    record Snapshot() {}
    static Snapshot snapshot(Context app) { return new Snapshot(); }
    static int smsSubscription(Snapshot s, String key) {
        for (int i=0;i<Fixture.slots.length();i++) {
            JSONObject slot = Fixture.slots.getJSONObject(i);
            if (slot.getString("id").equals(key)) return slot.getInt("sub_id");
        }
        throw new IllegalStateException();
    }
}
