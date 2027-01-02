package com.airsim.phonecontrol;

import android.content.Context;
import java.security.GeneralSecurityException;
import java.util.Arrays;
import org.json.JSONObject;

/** Local-only provisioning. The invitation is consumed by iOS and never reaches the Android device. */
final class PrivateRelaySetup {
    private PrivateRelaySetup() {}

    interface Endpoint {
        boolean busy();
        boolean confirm(JSONObject registration, JSONObject request, RelayEgressGate.Generation generation) throws Exception;
        void apply(JSONObject registration) throws Exception;
        void restored();
    }

    static JSONObject handle(Context context, String pairing, byte[] secret, JSONObject envelope)
            throws Exception {
        if (!RuntimeMode.isStandalone(context)) throw new IllegalStateException();
        return dispatch(context, AndroidAgentIdentity.agentID(context), pairing, secret, envelope, new Endpoint() {
            public boolean busy() { return VoWLANGatewayService.busyForPairing(); }
            public boolean confirm(JSONObject registration, JSONObject request, RelayEgressGate.Generation generation)
                    throws Exception {
                return new StandaloneRelayClient().postJSON(registration, "/v1/devices/register",
                        request, 7000, generation).optBoolean("registered");
            }
            public void apply(JSONObject registration) throws Exception {
                StandaloneAgentGateway.get(context).registerPairing(registration.toString());
            }
            public void restored() { StandaloneAgentService.start(context); }
        });
    }

    static synchronized JSONObject dispatch(Context context, String agentID, String pairing, byte[] secret,
                                            JSONObject envelope, Endpoint endpoint) throws Exception {
        var admission = RelayEgressGate.shared.generation();
        if (!admission.isCurrent() || !VoWLANPairingStore.isPaired(context, pairing))
            throw new IllegalStateException();
        JSONObject command = PrivateRelayWire.open(secret, false, envelope);
        String op = PrivateRelayWire.validateCommand(command, agentID);
        StandaloneAgentStore store = new StandaloneAgentStore(context);
        String request = command.getString("request_id");
        JSONObject reply = new JSONObject().put("request_id", request).put("op", op).put("agent_id", agentID);
        if ("sync_sms".equals(op)) {
            if (endpoint.busy()) throw new IllegalStateException();
            String encoded = command.getString("e2e_key");
            byte[] key = E2EPairingKey.take(command, true);
            if (key == null) throw new GeneralSecurityException();
            try {
                if (!java.util.Base64.getUrlEncoder().withoutPadding().encodeToString(key).equals(encoded))
                    throw new GeneralSecurityException();
                String kid = store.syncSMSKey(pairing, command, key, admission);
                return PrivateRelayWire.seal(secret, true, reply.put("configured", true).put("sms_key_id", kid)
                        .put("device_id", command.getString("device_id")).put("relay_url", command.getString("relay_url")));
            } finally { Arrays.fill(key, (byte) 0); }
        }
        JSONObject previous = store.registration();
        if (previous != null && previous.optBoolean("local_mode", false)) throw new IllegalStateException();
        if ("probe".equals(op)) return PrivateRelayWire.seal(secret, true, reply);

        if (endpoint.busy()) throw new IllegalStateException();
        String deviceID = command.getString("device_id");
        boolean replacing = "replace".equals(op);
        boolean wasPrivate = StandaloneAgentStore.isPrivate(previous);
        if ((replacing || "check_replace".equals(op)) && !wasPrivate)
            throw new GeneralSecurityException("no private profile");
        boolean sameDevice = wasPrivate && deviceID.equals(previous.getString("device_id"));
        if (wasPrivate) {
            boolean fromPrevious = replacing && previous.getString("device_id").equals(command.getString("previous_device_id"));
            if (!pairing.equals(previous.optString("private_pairing", "")) || !(sameDevice || fromPrevious))
                throw new GeneralSecurityException("different private profile");
        }
        if ("check_replace".equals(op)) {
            // Both sides must be able to return to the same SMS key before claiming an invite.
            byte[] offered = E2EPairingKey.take(command, true);
            if (offered == null) throw new GeneralSecurityException("missing key");
            try { checkCurrentKey(context, previous, offered, true); }
            finally { Arrays.fill(offered, (byte) 0); }
            reply.put("relay_url", previous.getString("relay_url"));
        } else if ("restore".equals(op)) {
            store.restoreBeforePrivate(deviceID);
            if (StandaloneAgentStore.isPrivate(previous)) {
                E2EKeyStore.remove(context, deviceID, previous.getString("relay_url"));
            }
            endpoint.restored();
        } else {
            JSONObject registration = command.getJSONObject("registration");
            byte[] key = E2EPairingKey.take(command, true);
            if (key == null) throw new GeneralSecurityException("missing key");
            try {
                StandaloneAgentStore.validateRegistration(registration);
                if (!StandaloneAgentStore.isPrivate(registration) || !deviceID.equals(registration.getString("device_id"))
                        || !registration.optBoolean("cloud_enabled", false)) throw new GeneralSecurityException();
                String url = registration.getString("relay_url");
                if (wasPrivate) {
                    boolean sameOrigin = url.equals(previous.getString("relay_url"));
                    boolean sameSecret = registration.getString("device_secret").equals(previous.getString("device_secret"));
                    if (sameOrigin != sameDevice || sameSecret != sameDevice)
                        throw new GeneralSecurityException("identity cannot move between origins");
                }
                if (replacing) {
                    checkCurrentKey(context, previous, key, sameDevice);
                    // A lost reply or a rollback to an unchanged phone is a read-only success.
                    if (sameDevice) return PrivateRelayWire.seal(secret, true,
                            reply.put("relay_url", url).put("device_id", deviceID).put("configured", true));
                }
                // Confirm the authenticated endpoint from this phone's own network before switching.
                var generation = RelayEgressGate.shared.generation();
                if (!endpoint.confirm(registration, RelayRegistrationPayload.forRelay(registration), generation)
                        || !generation.isCurrent() || endpoint.busy()
                        || !VoWLANPairingStore.isPaired(context, pairing)) throw new IllegalStateException();
                JSONObject current = store.registration();
                if (!java.util.Objects.equals(current == null ? null : current.toString(),
                        previous == null ? null : previous.toString())) throw new IllegalStateException();
                // Persist the key before publishing the new cloud recipient to any uploader.
                E2EKeyStore.save(context, deviceID, url, key);
                registration.put("android_agent_id", agentID).put("private_pairing", pairing);
                endpoint.apply(registration);
                // Private-to-private writes keep BEFORE_PRIVATE intact. Never activate the
                // pre-private endpoint in between, even for a single heartbeat.
                if (replacing) E2EKeyStore.remove(context, previous.getString("device_id"), previous.getString("relay_url"));
                reply.put("relay_url", url);
            } finally { Arrays.fill(key, (byte) 0); }
        }
        return PrivateRelayWire.seal(secret, true, reply.put("device_id", deviceID).put("configured", true));
    }

    private static void checkCurrentKey(Context context, JSONObject previous, byte[] candidate, boolean shouldMatch) throws Exception {
        byte[] existing = E2EKeyStore.forRegistration(context, previous);
        try {
            if (existing == null || java.security.MessageDigest.isEqual(existing, candidate) != shouldMatch)
                throw new GeneralSecurityException("unexpected replacement key");
        } finally { if (existing != null) Arrays.fill(existing, (byte) 0); }
    }
}
