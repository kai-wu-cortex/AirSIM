package com.airsim.phonecontrol;

import android.content.Context;
import android.content.SharedPreferences;

import org.json.JSONArray;
import org.json.JSONObject;

import java.net.URI;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.Locale;
import java.util.UUID;

/** Private persistent state for the Agent embedded in the standalone APK. */
final class StandaloneAgentStore {
    private static final String FILE = "standalone_agent";
    private static final String REGISTRATION = "registration";
    private static final String BEFORE_PRIVATE = "before_private_relay";
    private static final String LAST_ERROR = "last_error";
    private static final String LAST_HEARTBEAT = "last_heartbeat";
    private static final String LAST_SEEN = "last_seen";

    // The service that posts heartbeats and the UI gateway use different
    // store instances backed by the same registration preferences.
    private static final Object CONNECTION_LOCK = new Object();

    private final Context context;
    private final SharedPreferences preferences;

    StandaloneAgentStore(Context context) {
        this.context = context;
        preferences = context.getSharedPreferences(FILE, Context.MODE_PRIVATE);
    }

    JSONObject registration() {
        synchronized (CONNECTION_LOCK) {
            String encoded = preferences.getString(REGISTRATION, "");
            if (encoded == null || encoded.isBlank()) return null;
            try {
                JSONObject value = new JSONObject(encoded);
                if (normalizeIdentity(value)) {
                    preferences.edit().putString(REGISTRATION, value.toString()).apply();
                }
                return value;
            } catch (Exception error) {
                BridgeLog.error("standalone_registration_corrupt", error);
                return null;
            }
        }
    }

    /** Older/direct pairing records omitted the local identity; never let that
     * make every cloud cycle fail in StandaloneCloudMediaManager.identity(). */
    private boolean normalizeIdentity(JSONObject value) throws Exception {
        boolean changed = false;
        if (value.optString("android_agent_id", "").isBlank()) {
            value.put("android_agent_id", AndroidAgentIdentity.agentID(context)); changed = true;
        }
        if (value.optString("android_device_name", "").isBlank()) {
            value.put("android_device_name", AndroidAgentIdentity.deviceName()); changed = true;
        }
        if (value.optString("android_agent_kind", "").isBlank()) {
            value.put("android_agent_kind", RuntimeMode.isStandalone(context) ? "standalone" : "avf");
            changed = true;
        }
        if (value.optString("android_phone_number", "").isBlank()) {
            value.put("android_phone_number", AndroidAgentIdentity.phoneNumber(context)); changed = true;
        }
        return changed;
    }

    JSONObject saveRegistration(String encoded) throws Exception {
        synchronized (CONNECTION_LOCK) {
            JSONObject value = new JSONObject(encoded);
            validateRegistration(value);
            normalizeIdentity(value);
            boolean localMode = value.optBoolean("local_mode", false);
            if (localMode) value.put("cloud_enabled", false);
            if (value.has("device_id")) value.put("device_id", value.optString("device_id", "").trim());
            value.put("relay_url", trimTrailingSlash(value.optString("relay_url", "").trim()));
            for (String key : new String[]{"voip_token", "alert_token", "watch_voip_token",
                    "live_activity_push_to_start_token"}) {
                if (value.has(key)) value.put(key, value.optString(key, "").toLowerCase(Locale.ROOT));
            }
            var editor = preferences.edit().putString(REGISTRATION, value.toString()).remove(LAST_ERROR);
            JSONObject previous = registration();
            if (!sameConnection(previous, value)) editor.remove(LAST_HEARTBEAT).remove(LAST_SEEN);
            if (isPrivate(value)) {
                if (!isPrivate(previous)) editor.putString(BEFORE_PRIVATE, previous == null ? "" : previous.toString());
                if (!editor.commit()) throw new IllegalStateException("private_registration_save_failed");
            } else {
                editor.remove(BEFORE_PRIVATE).apply();
            }
            return value;
        }
    }

    // A SIM, display name or push-token update is not a new connection.
    private static boolean sameConnection(JSONObject old, JSONObject next) {
        return old != null && next != null && isPrivate(old) == isPrivate(next)
                && old.optBoolean("cloud_enabled", true) == next.optBoolean("cloud_enabled", true)
                && old.optBoolean("local_mode") == next.optBoolean("local_mode")
                && old.optString("device_id").equals(next.optString("device_id"))
                && old.optString("android_agent_id").equals(next.optString("android_agent_id"))
                && old.optString("relay_url").equals(next.optString("relay_url"))
                && old.optString("device_secret").equals(next.optString("device_secret"));
    }

    static boolean isPrivate(JSONObject value) {
        return value != null && "private_v1".equals(value.optString("relay_mode", ""));
    }

    void restoreBeforePrivate(String deviceID) throws Exception {
        synchronized (CONNECTION_LOCK) {
            JSONObject current = registration();
            if (!isPrivate(current)) return; // Retry a lost acknowledgement.
            if (!deviceID.equals(current.getString("device_id"))) throw new IllegalStateException("profile_changed");
            String previous = preferences.getString(BEFORE_PRIVATE, "");
            restoreSnapshot(previous);
            preferences.edit().remove(BEFORE_PRIVATE).remove(LAST_HEARTBEAT).remove(LAST_SEEN).remove(LAST_ERROR).apply();
        }
    }

    void restoreSnapshot(String encoded) throws Exception {
        synchronized (CONNECTION_LOCK) {
            var editor = preferences.edit();
            JSONObject value = null;
            if (encoded == null || encoded.isBlank()) {
                editor.remove(REGISTRATION);
            } else {
                value = new JSONObject(encoded);
                validateRegistration(value);
                editor.putString(REGISTRATION, value.toString());
            }
            if (!sameConnection(registration(), value)) editor.remove(LAST_HEARTBEAT).remove(LAST_SEEN).remove(LAST_ERROR);
            if (!editor.commit()) throw new IllegalStateException("registration_restore_failed");
        }
    }

    boolean configured() { return configured(registration()); }

    private static boolean configured(JSONObject value) {
        if (value != null && value.optBoolean("local_mode", false)) return true;
        return value != null && !value.optString("device_id", "").isBlank()
                && !value.optString("device_secret", "").isBlank()
                && !value.optString("relay_url", "").isBlank();
    }

    boolean cloudEnabled() { return cloudEnabled(registration()); }

    // Resolve eligibility and recipient from the same snapshot during re-pairing.
    String smsCloudRecipient() {
        JSONObject value = registration();
        return configured(value) && cloudEnabled(value) ? value.optString("device_id") : "";
    }

    private static boolean cloudEnabled(JSONObject value) {
        return !RelayEgressGate.shared.isBlocked() && value != null && !value.optBoolean("local_mode", false)
                && value.optBoolean("cloud_enabled", true);
    }

    JSONObject setCloudEnabled(boolean enabled) throws Exception {
        synchronized (CONNECTION_LOCK) {
            if (enabled && RelayEgressGate.shared.isBlocked()) throw new IllegalStateException("纯本地模式禁止云端连接");
            JSONObject value = registration();
            if (value == null) throw new IllegalStateException("尚未完成配对");
            if (enabled && value.optBoolean("local_mode", false)) {
                throw new IllegalArgumentException("本地模式不能启用云端模式");
            }
            value.put("cloud_enabled", enabled);
            return saveRegistration(value.toString());
        }
    }

    void recordSuccess() {
        preferences.edit().putLong(LAST_SEEN, System.currentTimeMillis()).remove(LAST_ERROR).apply();
    }

    void recordHeartbeat(JSONObject sent) {
        synchronized (CONNECTION_LOCK) {
            JSONObject current = registration();
            if (!cloudEnabled(current) || !sameConnection(current, sent)) return;
            long now = System.currentTimeMillis();
            preferences.edit().putLong(LAST_HEARTBEAT, now).putLong(LAST_SEEN, now).remove(LAST_ERROR).apply();
        }
    }

    void recordError(String error) {
        preferences.edit().putString(LAST_ERROR, DebugRedactor.sanitize(error)).apply();
    }

    String lastError() { return preferences.getString(LAST_ERROR, ""); }
    long lastSeen() { return preferences.getLong(LAST_SEEN, 0L); }
    long lastHeartbeat() { return preferences.getLong(LAST_HEARTBEAT, 0L); }

    JSONObject pushStatus() throws Exception {
        synchronized (CONNECTION_LOCK) {
            JSONObject registration = registration();
            boolean configured = registration != null;
            boolean localMode = configured && registration.optBoolean("local_mode", false);
            JSONObject result = new JSONObject()
                    .put("local_mode", localMode)
                    .put("cloud_enabled", !RelayEgressGate.shared.isBlocked() && configured && !localMode
                            && registration.optBoolean("cloud_enabled", true))
                    .put("configured", configured)
                    .put("call_push_ready", configured && (!registration.optString("voip_token", "").isEmpty()
                            || !registration.optString("watch_voip_token", "").isEmpty()))
                    .put("message_push_ready", configured && !registration.optString("alert_token", "").isEmpty())
                    .put("last_heartbeat_ms", cloudEnabled(registration) ? lastHeartbeat() : 0L)
                    .put("last_error", lastError())
                    .put("wan_interface", "android-default");
            if (configured) {
                if (isPrivate(registration)) result.put("relay_mode", "private_v1");
                result.put("device_id", registration.optString("device_id", ""));
                result.put("environment", registration.optString("environment", ""));
                result.put("relay_url", registration.optString("relay_url", ""));
                if (canSyncSMS(registration)) {
                    byte[] key = null;
                    try {
                        key = E2EKeyStore.forRegistration(context, registration);
                        if (key != null) result.put("sms_key_id", E2ESMSCrypto.keys(key).kid())
                                .put("android_agent_id", registration.getString("android_agent_id"));
                    } catch (GeneralSecurityException | RuntimeException unavailable) {
                        // Missing, pending or corrupt keys are never eligible for automatic replacement.
                    } finally { if (key != null) Arrays.fill(key, (byte) 0); }
                }
            }
            return result;
        }
    }

    private static boolean canSyncSMS(JSONObject registration) {
        return configured(registration) && cloudEnabled(registration) && !registration.has("relay_mode")
                && !registration.optString("android_agent_id", "").isBlank();
    }

    /** A sealed refresh only repairs an existing key. Never normalize, save or switch a registration here. */
    String syncSMSKey(String pairing, JSONObject command, byte[] proposed, RelayEgressGate.Generation admission)
            throws Exception {
        synchronized (CONNECTION_LOCK) {
            JSONObject current = new JSONObject(preferences.getString(REGISTRATION, ""));
            String deviceID = command.getString("device_id");
            String relayURL = command.getString("relay_url");
            String secret = command.getString("device_secret");
            if (!canSyncSMS(current) || !current.getString("android_agent_id").equals(command.getString("agent_id"))
                    || !current.getString("device_id").equals(deviceID) || !current.getString("relay_url").equals(relayURL)
                    || !MessageDigest.isEqual(current.getString("device_secret").getBytes(StandardCharsets.UTF_8),
                            secret.getBytes(StandardCharsets.UTF_8)) || !deviceID.equals(iphoneDeviceID(secret)))
                throw new GeneralSecurityException();
            synchronized (VoWLANPairingStore.class) {
                var active = VoWLANPairingStore.records(context);
                if (active.stream().noneMatch(record -> record.id().equals(pairing))) throw new GeneralSecurityException();
                synchronized (RelayEgressGate.shared) {
                    if (!admission.isCurrent()) throw new GeneralSecurityException();
                    return E2EKeyStore.sync(context, deviceID, relayURL, pairing,
                            active.size() == 1, command.getString("expected_kid"), proposed);
                }
            }
        }
    }

    // Mirrors iOS PushDeviceIdentity. An ordinary push-token refresh alone cannot vouch for the owner.
    private static String iphoneDeviceID(String secret) throws GeneralSecurityException {
        byte[] bytes = MessageDigest.getInstance("SHA-256").digest(secret.getBytes(StandardCharsets.UTF_8));
        bytes[6] = (byte) ((bytes[6] & 0x0f) | 0x40);
        bytes[8] = (byte) ((bytes[8] & 0x3f) | 0x80);
        ByteBuffer id = ByteBuffer.wrap(bytes);
        return new UUID(id.getLong(), id.getLong()).toString();
    }

    /** The current cloud registration's E2E SMS key, or null (AVF, local mode, or no key yet). */
    static byte[] currentE2EKey(Context context) {
        try {
            return E2EKeyStore.forRegistration(context, new StandaloneAgentStore(context).registration());
        } catch (RuntimeException unreadable) {
            return null;
        }
    }

    static void validateRegistration(JSONObject value) throws Exception {
        // Local claim metadata never belongs in the stored or relayed registration.
        value.remove("e2e_key");
        value.remove("pairing_client_id");
        if (value.has("relay_mode") && (!isPrivate(value) || value.optBoolean("local_mode", false)))
            throw new IllegalArgumentException("不支持的中继模式");
        if (value.optBoolean("local_mode", false)) {
            if (value.optBoolean("cloud_enabled", false)) {
                throw new IllegalArgumentException("本地模式不能启用云端模式");
            }
            return;
        }
        String deviceID = value.optString("device_id", "").trim();
        String secret = value.optString("device_secret", "");
        String bundleID = value.optString("bundle_id", "").trim();
        String environment = value.optString("environment", "");
        String relayURL = value.optString("relay_url", "").trim();
        if (deviceID.isEmpty() || deviceID.length() > 128) throw new IllegalArgumentException("device_id 无效");
        if (secret.length() < 16 || secret.length() > 512) throw new IllegalArgumentException("device_secret 无效");
        if (bundleID.isEmpty() || bundleID.length() > 255) throw new IllegalArgumentException("bundle_id 无效");
        if (!"sandbox".equals(environment) && !"production".equals(environment)) {
            throw new IllegalArgumentException("environment 必须是 sandbox 或 production");
        }
        URI relay = URI.create(relayURL);
        if (!"https".equalsIgnoreCase(relay.getScheme()) || relay.getHost() == null
                || relay.getRawUserInfo() != null) {
            throw new IllegalArgumentException("relay_url 必须是无凭据的 HTTPS 地址");
        }
        boolean hasToken = false;
        for (String key : new String[]{"voip_token", "alert_token", "watch_voip_token",
                "live_activity_push_to_start_token"}) {
            String token = value.optString(key, "");
            if (!token.isEmpty()) {
                hasToken = true;
                if ((token.length() & 1) != 0 || !token.matches("[0-9a-fA-F]{16,512}")) {
                    throw new IllegalArgumentException(key + " 无效");
                }
            }
        }
        if (isPrivate(value)) {
            if (!value.getString("device_id").matches("[0-9a-f]{32}") || !secret.matches("[0-9a-f]{64}") ||
                    !relayURL.matches("https://[a-z0-9.-]+(:[0-9]{1,5})?") ||
                    relay.getPort() == 0 || relay.getPort() > 65535 || relay.getHost().endsWith(".") ||
                    !relayURL.equals(value.getString("relay_url"))) throw new IllegalArgumentException("自建中继配置无效");
            for (String field : new String[]{"voip_token", "alert_token", "watch_voip_token", "watch_bundle_id",
                    "live_activity_push_to_start_token", "invite", "ticket", "vowlan_secret", "wake_gateway"}) {
                if (value.has(field)) throw new IllegalArgumentException("自建中继不能接收推送凭据");
            }
        } else if (!hasToken) throw new IllegalArgumentException("至少需要一个 APNs token");
        String watchToken = value.optString("watch_voip_token", "");
        if (!watchToken.isEmpty() && !(bundleID + ".watchkitapp").equals(value.optString("watch_bundle_id", ""))) {
            throw new IllegalArgumentException("watch_bundle_id 与主应用不匹配");
        }
        JSONArray capabilities = value.optJSONArray("agent_media_capabilities");
        if (capabilities == null) {
            value.put("agent_media_capabilities", new JSONArray().put("legacy_pcm"));
        }
    }

    private static String trimTrailingSlash(String value) {
        while (value.endsWith("/")) value = value.substring(0, value.length() - 1);
        return value;
    }
}
