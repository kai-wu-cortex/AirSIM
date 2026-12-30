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
        if (RelayEgressGate.shared.isBlocked() || !VoWLANPairingStore.isPaired(context, pairing))
            throw new IllegalStateException();
        JSONObject command = PrivateRelayWire.open(secret, false, envelope);
        String op = PrivateRelayWire.validateCommand(command, agentID);
        StandaloneAgentStore store = new StandaloneAgentStore(context);
        JSONObject previous = store.registration();
        if (previous != null && previous.optBoolean("local_mode", false)) throw new IllegalStateException();
        String request = command.getString("request_id");
        JSONObject reply = new JSONObject().put("request_id", request).put("op", op).put("agent_id", agentID);
        if ("probe".equals(op)) return PrivateRelayWire.seal(secret, true, reply);

        if (endpoint.busy()) throw new IllegalStateException();
        String deviceID = command.getString("device_id");
        if (StandaloneAgentStore.isPrivate(previous) &&
                (!deviceID.equals(previous.getString("device_id")) ||
                !pairing.equals(previous.optString("private_pairing", "")))) {
            throw new GeneralSecurityException("different private profile");
        }
        if ("restore".equals(op)) {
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
                if (StandaloneAgentStore.isPrivate(previous) &&
                        (!url.equals(previous.getString("relay_url")) ||
                         !registration.getString("device_secret").equals(previous.getString("device_secret")))) {
                    throw new GeneralSecurityException("identity cannot move between origins");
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
                reply.put("relay_url", url);
            } finally { Arrays.fill(key, (byte) 0); }
        }
        return PrivateRelayWire.seal(secret, true, reply.put("device_id", deviceID).put("configured", true));
    }
}
