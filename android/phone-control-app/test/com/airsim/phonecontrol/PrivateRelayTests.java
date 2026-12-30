package com.airsim.phonecontrol;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Base64;
import org.json.JSONObject;

public final class PrivateRelayTests {
    private interface Step { void run() throws Exception; }

    static void fails(Step step) {
        try { step.run(); } catch (Exception expected) { return; }
        throw new AssertionError("unexpectedly accepted invalid input");
    }

    public static void main(String[] args) throws Exception {
        var vector = new JSONObject(Files.readString(Path.of(args[0])));
        byte[] secret = Base64.getDecoder().decode(vector.getString("secret"));
        JSONObject probe = PrivateRelayWire.open(secret, false, vector.getJSONObject("request"));
        assert "probe".equals(PrivateRelayWire.validateCommand(probe, "any"));
        assert vector.getString("request_id").equals(probe.getString("request_id"));
        JSONObject reply = PrivateRelayWire.open(secret, true, vector.getJSONObject("reply"));
        assert vector.getString("agent_id").equals(reply.getString("agent_id"));
        fails(() -> PrivateRelayWire.open(secret, true, vector.getJSONObject("request")));
        fails(() -> PrivateRelayWire.open(new byte[32], false, vector.getJSONObject("request")));
        fails(() -> PrivateRelayWire.open(secret, false, vector.getJSONObject("request").put("v", 2)));
        JSONObject reg = new JSONObject().put("device_id",vector.getString("device_id"))
                .put("device_secret",vector.getString("device_secret")).put("bundle_id","com.example.airsim")
                .put("environment","sandbox").put("relay_url","https://192.0.2.1:8443");
        fails(() -> StandaloneAgentStore.validateRegistration(reg));
        reg.put("relay_mode","private_v1");
        StandaloneAgentStore.validateRegistration(reg);
        for (String key : new String[]{"voip_token","watch_voip_token","alert_token","invite","ticket","vowlan_secret"})
            fails(() -> StandaloneAgentStore.validateRegistration(new JSONObject(reg.toString()).put(key,"a".repeat(64))));
        for (String url : new String[]{"https://user@example.com","http://example.com","https://test.org/a",
                "https://test.org?q=1","https://test.org#foo","https://test.org:0","https://test.org:65536"})
            fails(() -> StandaloneAgentStore.validateRegistration(new JSONObject(reg.toString()).put("relay_url",url)));
        JSONObject stored = new JSONObject(reg.toString()).put("private_pairing","local").put("alert_token","hidden")
                .put("e2e_key","hidden").put("notification_forwarding","hidden");
        JSONObject filtered = RelayRegistrationPayload.forRelay(stored);
        assert "private_v1".equals(filtered.getString("relay_mode"));
        assert !filtered.has("relay_url") && !filtered.has("private_pairing") && !filtered.toString().contains("hidden");
        var cmd = probe.put("op","apply").put("agent_id","phone").put("registration",reg)
                .put("device_id",reg.get("device_id"));
        assert "apply".equals(PrivateRelayWire.validateCommand(cmd,"phone"));
        fails(() -> PrivateRelayWire.validateCommand(cmd,"different"));
        JSONObject sealed = PrivateRelayWire.seal(secret,false,cmd);
        assert !sealed.toString().contains(reg.getString("device_secret"));
        assert !sealed.toString().contains("192.0.2");
        assert reg.getString("relay_url").equals(PrivateRelayWire.open(secret,false,sealed)
                .getJSONObject("registration").getString("relay_url"));
        assert !sealed.toString().equals(PrivateRelayWire.seal(secret,false,cmd).toString());
        assert VoWLANControlPolicy.allowed("POST","/api/push/private");
        assert !VoWLANControlPolicy.allowed("GET","/api/push/private");
        fails(() -> CloudSMSEvent.body(new JSONObject(),new JSONObject(),"now",null,true));
        String longText = "测试".repeat(500);
        assert new JSONObject(E2ESMSCrypto.plaintext("sender",longText,"now")).getBoolean("truncated");
        String larger = E2ESMSCrypto.plaintext("sender",longText,"now","SIM 1",1,null,null,true);
        assert !new JSONObject(larger).getBoolean("truncated");
        String huge = E2ESMSCrypto.plaintext("sender",longText.repeat(4),"now","SIM 2",2,null,null,true);
        assert new JSONObject(huge).getBoolean("truncated");
        assert E2ESMSCrypto.keys(secret).seal(huge,"id","agent","sms").ciphertext().length()<=8192;
        System.out.println("PrivateRelayTests passed");
    }
}
