package com.airsim.phonecontrol;

import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.Proxy;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.Base64;
import java.util.UUID;
import org.json.JSONObject;

/** Synthetic counterpart for the macOS Vision / Swift / Docker protocol test. Loopback only. */
public final class PrivateRelayDockerPeer extends PrivateRelaySetupTests.Fake {
    private final int port;
    private static final String AGENT = "test-standalone";

    private PrivateRelayDockerPeer(int port) {
        if (port < 1024 || port > 65535) throw new IllegalArgumentException();
        this.port = port;
    }

    private JSONObject post(String path, JSONObject json) throws Exception {
        var url = new URL("http://127.0.0.1:" + port + path);
        var conn = (HttpURLConnection) url.openConnection(Proxy.NO_PROXY);
        try {
            conn.setInstanceFollowRedirects(false);
            conn.setConnectTimeout(3000);
            conn.setReadTimeout(5000);
            conn.setRequestMethod("POST");
            conn.setDoOutput(true);
            conn.setRequestProperty("Content-Type","application/json");
            try (OutputStream out = conn.getOutputStream()) { out.write(json.toString().getBytes(StandardCharsets.UTF_8)); }
            int code = conn.getResponseCode();
            if (code != 200 && code != 202) throw new AssertionError("Unexpected Relay status " + code);
            try (var input = conn.getInputStream()) {
                return new JSONObject(new String(input.readAllBytes(), StandardCharsets.UTF_8));
            }
        } finally { conn.disconnect(); }
    }

    @Override public boolean confirm(JSONObject reg, JSONObject request, RelayEgressGate.Generation generation)
            throws Exception {
        if (!"https://relay.example:8443".equals(reg.getString("relay_url"))) throw new AssertionError();
        assert !request.has("alert_token") && !request.has("voip_token") && !request.has("relay_url");
        return post("/v1/devices/register", request).getBoolean("registered");
    }

    @Override public void apply(JSONObject reg) throws Exception {
        reg.put("android_device_name","fixture").put("android_agent_kind","standalone").put("android_phone_number","fixture");
        store.saveRegistration(reg.toString());
    }

    private JSONObject identity(JSONObject reg) throws Exception {
        return new JSONObject().put("agent_id",AGENT).put("device_id",reg.getString("device_id"))
                .put("device_secret",reg.getString("device_secret"));
    }

    private void publish() throws Exception {
        JSONObject reg = store.registration();
        var key = E2EKeyStore.forRegistration(context, reg);
        String timestamp = Instant.now().toString();
        var sms = new JSONObject().put("delivery_id","sms-fixture").put("sender","synthetic-sender")
                .put("content","双卡短信测试".repeat(220)).put("sim_slot","SIM 2").put("sim_sub_id",42);
        JSONObject body = CloudSMSEvent.body(identity(reg),sms,timestamp,E2ESMSCrypto.keys(key),true);
        assert !body.toString().contains("synthetic-sender") && !body.has("content") && !body.has("sim_slot");
        post("/v1/events/sms",body);
        post("/v2/events/call",identity(reg).put("event","incoming_call").put("generation",1)
                .put("call_uuid", UUID.randomUUID().toString()).put("call_id","synthetic-call")
                .put("issued_at",timestamp).put("expires_at",Instant.now().plusSeconds(30).toString())
                .put("number","test").put("call_secret",UUID.randomUUID().toString()));
    }

    public static void main(String[] args) throws Exception {
        var peer = new PrivateRelayDockerPeer(Integer.parseInt(args[0]));
        var input = new JSONObject(new String(System.in.readAllBytes(), StandardCharsets.UTF_8));
        byte[] secret = Base64.getDecoder().decode(input.getString("secret"));
        String encoded = Base64.getUrlEncoder().withoutPadding().encodeToString(secret);
        VoWLANPairingStore.saveEncoded(peer.context,encoded);
        RelayEgressGate.shared.enableAfterRestore();
        JSONObject reply = PrivateRelaySetup.dispatch(peer.context, AGENT, VoWLANPairingStore.pairingID(encoded),
                secret, input.getJSONObject("envelope"), peer);
        peer.publish();
        System.out.print(reply);
    }
}
