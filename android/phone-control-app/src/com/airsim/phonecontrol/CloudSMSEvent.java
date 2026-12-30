package com.airsim.phonecontrol;

import org.json.JSONObject;

/** One /v1/events/sms body: today's plaintext without an E2E key, an envelope only with one (issue #24). */
final class CloudSMSEvent {
    private CloudSMSEvent() {}

    /** With keys, a failure to seal throws: an SMS of a keyed registration is never uploaded in plaintext. */
    static JSONObject body(JSONObject identity, JSONObject source, String timestamp, E2ESMSCrypto.Keys keys)
            throws Exception {
        return body(identity, source, timestamp, keys, false);
    }

    static JSONObject body(JSONObject identity, JSONObject source, String timestamp, E2ESMSCrypto.Keys keys, boolean privateInbox)
            throws Exception {
        if (privateInbox && keys == null) throw new IllegalStateException("private SMS requires encryption");
        String deliveryID = source.optString("delivery_id");
        JSONObject body = identity.put("event", "incoming_sms").put("delivery_id", deliveryID);
        // Carry the original device receipt through retries. The carrier's
        // timestamp may predate delivery by hours even for a brand-new SMS.
        long receivedAt = source.optLong("received_at_ms", 0);
        if (receivedAt > 0) body.put("received_at_ms", receivedAt);
        if (keys == null) {
            return body.put("sender", source.optString("sender")).put("content", source.optString("content"))
                    .put("sim_slot", source.optString("sim_slot")).put("timestamp", timestamp);
        }
        // Only the sealed payload may contain the subscriber's number or subscription details.
        String plaintext = E2ESMSCrypto.plaintext(source.optString("sender"), source.optString("content"), timestamp,
                source.optString("sim_slot"), source.optInt("sim_sub_id", -1),
                source.optString("sim_number"), source.optString("sim_carrier"), privateInbox);
        E2ESMSCrypto.Envelope envelope = keys.seal(plaintext, identity.getString("device_id"),
                identity.getString("agent_id"), deliveryID);
        return body.put("timestamp", timestamp).put("e2e", new JSONObject().put("v", 1)
                .put("kid", envelope.kid()).put("n", envelope.nonce()).put("ct", envelope.ciphertext()));
    }
}
