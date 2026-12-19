package com.airsim.phonecontrol;

import android.content.Context;
import android.telecom.Call;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import org.json.JSONObject;
import java.util.Arrays;
import java.util.Base64;

/** An updated iPhone may rotate only its own credentials, including in pure local mode. */
public final class VoWLANPairingStoreTests {
    private static final String A = "db87513e-b128-4b28-a645-fb4d05bacd20";
    private static final String B = "fe29fbf7-3790-4063-8014-f78a25266a40";

    private static byte[] secret(int i) {
        byte[] bytes = new byte[32];
        Arrays.fill(bytes, (byte) i);
        return bytes;
    }

    private static String encoded(int i) {
        return Base64.getUrlEncoder().withoutPadding().encodeToString(secret(i));
    }

    private static VoWLANPairingStore.Record match(Context context, int i) {
        return VoWLANPairingStore.match(context, VoWLANAuth.sign(secret(i), "fixture"), "fixture", 1, 1);
    }

    private static void claim(Context context, boolean local, String id, int key) throws Exception {
        JSONObject registration = new JSONObject().put("local_mode", local).put("pairing_client_id", id);
        if (!local) registration.put("device_id", "relay-identity");
        String hash = VoWLANPairingStore.takeClientHash(registration);
        assert !registration.has("pairing_client_id") : "installation ID leaked to agent";
        VoWLANPairingStore.saveEncoded(context, encoded(key), hash);
    }

    private static void rejectBusyClaim(Context context, String clientID) throws Exception {
        PairingSession session = PairingSession.create(System.currentTimeMillis());
        var client = PairingCrypto.generateKeyMaterial();
        byte[] key = PairingCrypto.deriveKey(PairingCrypto.sharedSecret(client.privateRaw, session.publicKey()),
                session.id(), session.code());
        var registration = new JSONObject().put("pairing_client_id", clientID)
                .put("local_mode", true).put("vowlan_secret", encoded(90));
        byte[] sealed = PairingCrypto.seal(registration.toString().getBytes(StandardCharsets.UTF_8), key, session.id());
        byte[] body = new JSONObject().put("version", 1).put("session_id", session.id())
                .put("client_public_key", PairingCrypto.base64URL(client.publicRaw))
                .put("sealed_registration", PairingCrypto.base64URL(sealed)).toString().getBytes(StandardCharsets.UTF_8);
        String[] failure = {""};
        var listener = new PairingServer.Listener() {
            public void onStarted(String code, String address, long expiry) { }
            public void onSaved(boolean localMode, boolean smsKey, boolean gateway) {
                throw new AssertionError("claimed while a call was running");
            }
            public void onFailed(String message) { failure[0] = message; }
        };
        try (var server = new PairingServer(context, listener);
             var socket = new ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"));
             var phone = new Socket("127.0.0.1", socket.getLocalPort())) {
            phone.setSoTimeout(3000);
            try (var peer = socket.accept()) {
                String headers = "POST /pair/v1/claim HTTP/1.1\r\nContent-Length: " + body.length + "\r\n\r\n";
                phone.getOutputStream().write(headers.getBytes(StandardCharsets.US_ASCII));
                phone.getOutputStream().write(body);
                assert server.handle(peer, session);
            }
            String result = new String(phone.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
            assert result.startsWith("HTTP/1.1 409 ") && result.contains("call_in_progress");
            assert failure[0].contains("通话结束");
        }
    }

    public static void main(String[] args) throws Exception {
        Context context = new Context();
        var storage = context.getSharedPreferences("vowlan_pairing", 0);
        storage.edit().putString("secret_v1", encoded(1)).apply();
        VoWLANPairingStore.saveEncoded(context, encoded(2));
        claim(context, true, null, 3);
        claim(context, true, "", 4);
        claim(context, true, A, 5);
        claim(context, true, B, 6);
        String oldID = match(context, 5).id();
        assert VoWLANPairingStore.isPaired(context, oldID);
        assert !storage.getString("records_v2", "").contains(A) : "raw client ID persisted";

        var call = new Call(Call.STATE_ACTIVE);
        CallRepository.add(call);
        try {
            rejectBusyClaim(context, A);
            rejectBusyClaim(context, null);
            assert match(context, 5) != null && match(context, 90) == null : "busy claim rotated credentials";
            call.setStateForTest(Call.STATE_HOLDING);
            assert VoWLANGatewayService.busyForPairing();
            call.disconnect();
            assert !VoWLANGatewayService.busyForPairing() : "ended call blocks new pairing";
        } finally { CallRepository.remove(call); }

        RemoteAudioSessionRegistry.setVoWLAN(true);
        try {
            rejectBusyClaim(context, A);
            assert match(context, 5) != null && match(context, 90) == null : "live PCM lost its credential";
        } finally { RemoteAudioSessionRegistry.setVoWLAN(false); }
        assert !VoWLANGatewayService.busyForPairing();

        context = context.reopen();
        claim(context, false, A.toUpperCase(java.util.Locale.ROOT), 7);
        assert !VoWLANPairingStore.isPaired(context, oldID) : "cached grant survived rotation";
        assert match(context, 5) == null : "retired secret can still authenticate";
        assert match(context, 7) != null;
        assert VoWLANPairingStore.records(context).size() == 6;
        for (int key : new int[]{1, 2, 3, 4, 6}) assert match(context, key) != null : "lost key " + key;

        VoWLANPairingStore.saveEncoded(context, encoded(7));
        claim(context, true, A, 8);
        assert match(context, 7) == null && match(context, 8) != null : "cloud to local rotation failed";
        claim(context, true, "00000000-0000-0000-0000-000000000000", 9);
        claim(context, true, "00000000-0000-0000-0000-000000000000", 10);
        assert match(context, 9) != null && match(context, 10) != null : "merged placeholder IDs";
        claim(context, false, null, 11);
        claim(context, false, null, 12);
        assert match(context, 11) != null && match(context, 12) != null : "merged by cloud registration";
        for (int key = 13; key < 32; key++) claim(context, true, B, key);
        assert match(context, 6) == null && match(context, 31) != null;
        assert match(context, 1) != null && match(context, 8) != null : "rotation evicted another device";
        assert VoWLANPairingStore.records(context).size() == 10;
        System.out.println("VoWLANPairingStoreTests passed");
    }
}
