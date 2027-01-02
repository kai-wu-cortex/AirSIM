package com.airsim.phonecontrol;

import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.SecureRandom;
import java.util.Arrays;
import java.util.Base64;
import javax.crypto.Cipher;
import javax.crypto.Mac;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import org.json.JSONObject;

/**
 * The existing VoWLAN signature authenticates the route but does not hide an HTTP body.
 * Seal both halves of the exchange to the matched pairing. Different request/reply keys
 * and the echoed random request_id prevent a reflected or stale acknowledgement.
 */
final class PrivateRelayWire {
    private static final SecureRandom RANDOM = new SecureRandom();

    private PrivateRelayWire() {}

    private static Cipher cipher(int mode, byte[] secret, boolean reply, byte[] nonce) throws Exception {
        if (secret.length < 32) throw new GeneralSecurityException("invalid pairing");
        byte[] label = ("AirSIM/private-config/v1/" + (reply ? "reply" : "request")).getBytes(StandardCharsets.UTF_8);
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(secret, "HmacSHA256"));
        byte[] key = mac.doFinal(label);
        try {
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(mode, new SecretKeySpec(key, "AES"), new GCMParameterSpec(128, nonce));
            cipher.updateAAD(label);
            return cipher;
        } finally { Arrays.fill(key, (byte) 0); }
    }

    static JSONObject seal(byte[] secret, boolean reply, JSONObject value) throws Exception {
        byte[] nonce = new byte[12];
        RANDOM.nextBytes(nonce);
        byte[] plaintext = value.toString().getBytes(StandardCharsets.UTF_8);
        try {
            byte[] encrypted = cipher(Cipher.ENCRYPT_MODE, secret, reply, nonce).doFinal(plaintext);
            byte[] combined = Arrays.copyOf(nonce, nonce.length + encrypted.length);
            System.arraycopy(encrypted, 0, combined, nonce.length, encrypted.length);
            return new JSONObject().put("v", 1).put("box", Base64.getEncoder().encodeToString(combined));
        } finally { Arrays.fill(plaintext, (byte) 0); }
    }

    static JSONObject open(byte[] secret, boolean reply, JSONObject envelope) throws Exception {
        String text = envelope.getString("box");
        if (envelope.getInt("v") != 1 || envelope.length() != 2 || text.length() > 32_768)
            throw new GeneralSecurityException("invalid private configuration");
        byte[] data = Base64.getDecoder().decode(text);
        if (data.length < 30) throw new GeneralSecurityException("short configuration");
        byte[] clear = cipher(Cipher.DECRYPT_MODE, secret, reply, Arrays.copyOf(data, 12))
                .doFinal(data, 12, data.length - 12);
        try { return new JSONObject(new String(clear, StandardCharsets.UTF_8)); }
        finally { Arrays.fill(clear, (byte) 0); }
    }

    static String validateCommand(JSONObject command, String agentID) throws Exception {
        if (!command.getString("request_id").matches("[a-f0-9]{32}")) throw new GeneralSecurityException();
        String op = command.getString("op");
        if ("probe".equals(op)) return op;
        if (!agentID.equals(command.getString("agent_id"))) throw new GeneralSecurityException("wrong target");
        if ("sync_sms".equals(op)) {
            // Ordinary push identities use an iPhone UUID, unlike private Relay profiles.
            if (command.length() != 8) throw new GeneralSecurityException();
            for (String field : new String[]{"op", "request_id", "agent_id", "device_id", "device_secret",
                    "relay_url", "expected_kid", "e2e_key"}) {
                if (!(command.opt(field) instanceof String)) throw new GeneralSecurityException();
            }
            if (!command.getString("expected_kid").matches("[0-9a-f]{8}")) throw new GeneralSecurityException();
            return op;
        }
        if (!("apply".equals(op) || "restore".equals(op) || "check_replace".equals(op) || "replace".equals(op)))
            throw new GeneralSecurityException("wrong target");
        if (!command.getString("device_id").matches("[a-f0-9]{32}")) throw new GeneralSecurityException();
        if ("replace".equals(op)) {
            String expected = command.getString("previous_device_id");
            if (!expected.matches("[a-f0-9]{32}") || expected.equals(command.getString("device_id")))
                throw new GeneralSecurityException("invalid previous identity");
        } else if (command.has("previous_device_id")) throw new GeneralSecurityException("unexpected replacement");
        return op;
    }
}
