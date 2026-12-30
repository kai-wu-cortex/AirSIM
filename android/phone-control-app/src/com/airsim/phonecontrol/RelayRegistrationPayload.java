package com.airsim.phonecontrol;

import org.json.JSONException;
import org.json.JSONObject;

/**
 * The registration fields the Relay reads (validateRegistration and registerDevice). Nothing else
 * leaves the phone: not the VoWLAN or E2E keys, notification webhooks, or the Android identity.
 */
final class RelayRegistrationPayload {
    static final String[] FIELDS = {
            "device_id", "device_secret", "voip_token", "alert_token", "watch_voip_token", "watch_bundle_id",
            "live_activity_push_to_start_token", "live_activity_presentation", "bundle_id", "environment",
            "media_transport", "app_media_capabilities", "agent_media_capabilities", "force_legacy_pcm"};

    private RelayRegistrationPayload() {}

    /** What one sync covers: the payload and the Relay it went to, so a new Relay URL re-registers at once. */
    static String syncKey(JSONObject stored) throws JSONException {
        return stored.optString("relay_url", "") + "\n" + forRelay(stored);
    }

    static JSONObject forRelay(JSONObject stored) throws JSONException {
        JSONObject payload = new JSONObject();
        boolean privateRelay = "private_v1".equals(stored.optString("relay_mode", ""));
        if (privateRelay) payload.put("relay_mode", "private_v1");
        for (String field : FIELDS) {
            if (privateRelay && (field.endsWith("_token") || "watch_bundle_id".equals(field))) continue;
            if (stored.has(field)) payload.put(field, stored.get(field));
        }
        return payload;
    }
}
