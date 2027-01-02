package com.airsim.phonecontrol;

import android.content.Context;
import android.content.SharedPreferences;

import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.Base64;

import org.json.JSONObject;

/** Per-iPhone and Relay SMS key. Only authenticated, sealed local exchanges may write it. */
final class E2EKeyStore {
    private static final String FILE = "e2e_sms_keys";

    private E2EKeyStore() {}

    // Persist a fail-closed marker before publishing a first encrypted registration.
    // A background flush must never observe a new registration with no key and send plaintext.
    static void prepareEncryptedPairing(Context context, String deviceID, String relayURL) {
        prepareEncryptedPairing(preferences(context), deviceID, relayURL);
    }

    static synchronized void prepareEncryptedPairing(SharedPreferences preferences, String deviceID, String relayURL) {
        String entry = entry(deviceID, relayURL);
        if (preferences.getString(entry, null) == null
                && !preferences.edit().putString(entry, "pending-encrypted-pairing").commit()) {
            throw new IllegalStateException("E2E pairing marker could not be saved");
        }
    }

    static void save(Context context, String deviceID, String relayURL, byte[] key) {
        save(preferences(context), deviceID, relayURL, key);
    }

    static void saveForPairing(Context context, String deviceID, String relayURL, byte[] key, String pairing) {
        save(preferences(context), deviceID, relayURL, key, pairing);
    }

    static byte[] forRegistration(Context context, JSONObject registration) {
        return forRegistration(preferences(context), registration);
    }

    static boolean remove(Context context, String deviceID, String relayURL) {
        return remove(preferences(context), deviceID, relayURL);
    }

    /** Re-pairing without a key: the old one would seal SMS this iPhone no longer opens. */
    static synchronized boolean remove(SharedPreferences preferences, String deviceID, String relayURL) {
        if (deviceID == null || deviceID.trim().isEmpty()) return false;
        String entry = entry(deviceID, relayURL);
        if (preferences.getString(entry, null) == null) return false;
        if (!preferences.edit().remove(entry).remove(entry + "|pairing").commit())
            throw new IllegalStateException("E2E key could not be removed");
        return true;
    }

    static void save(SharedPreferences preferences, String deviceID, String relayURL, byte[] key) {
        save(preferences, deviceID, relayURL, key, null);
    }

    private static synchronized void save(SharedPreferences preferences, String deviceID, String relayURL,
                                          byte[] key, String pairing) {
        if (key == null || key.length != 32 || deviceID == null || deviceID.trim().isEmpty()) {
            throw new IllegalArgumentException("invalid E2E key entry");
        }
        String encoded = Base64.getUrlEncoder().withoutPadding().encodeToString(key);
        String entry = entry(deviceID, relayURL);
        var editor = preferences.edit().putString(entry, encoded);
        if (pairing == null) editor.remove(entry + "|pairing");
        else editor.putString(entry + "|pairing", pairing);
        if (!editor.commit()) {
            throw new IllegalStateException("E2E key could not be saved");
        }
    }

    /** Called with the registration and active VoWLAN pairings locked. Serialize with pairing writes too. */
    static synchronized String sync(Context context, String deviceID, String relayURL, String pairing,
                                    boolean solePairing, String expectedKid, byte[] proposed) throws GeneralSecurityException {
        SharedPreferences preferences = preferences(context);
        String owner = preferences.getString(entry(deviceID, relayURL) + "|pairing", null);
        // Prior versions had no owner. Never guess among multiple paired iPhones.
        if (owner == null ? !solePairing : !owner.equals(pairing))
            throw new GeneralSecurityException();
        byte[] current = key(preferences, deviceID, relayURL);
        if (current == null) throw new GeneralSecurityException();
        try {
            String kid = E2ESMSCrypto.keys(proposed).kid();
            if (MessageDigest.isEqual(current, proposed)) return kid; // Acknowledgement lost.
            if (!E2ESMSCrypto.keys(current).kid().equals(expectedKid) || kid.equals(expectedKid))
                throw new GeneralSecurityException();
            save(preferences, deviceID, relayURL, proposed, pairing);
            return kid;
        } finally { Arrays.fill(current, (byte) 0); }
    }

    static byte[] key(SharedPreferences preferences, String deviceID, String relayURL) {
        String stored = preferences.getString(entry(deviceID, relayURL), null);
        if (stored == null) return null;
        try {
            byte[] key = Base64.getUrlDecoder().decode(stored);
            if (key.length != 32) throw new IllegalArgumentException("invalid key length");
            return key;
        } catch (IllegalArgumentException corrupt) {
            throw new IllegalStateException("Stored SMS encryption key is invalid; re-pair before uploading", corrupt);
        }
    }

    /** Null for a local-mode or incomplete registration: its SMS never reach the Relay encrypted. */
    static byte[] forRegistration(SharedPreferences preferences, JSONObject registration) {
        if (registration == null || registration.optBoolean("local_mode", false)) return null;
        String deviceID = registration.optString("device_id", "").trim();
        return deviceID.isEmpty() ? null : key(preferences, deviceID, registration.optString("relay_url", ""));
    }

    private static String entry(String deviceID, String relayURL) {
        String relay = relayURL == null ? "" : relayURL.trim();
        while (relay.endsWith("/")) relay = relay.substring(0, relay.length() - 1);
        return deviceID.trim() + "|" + relay;
    }

    private static SharedPreferences preferences(Context context) {
        return context.getSharedPreferences(FILE, Context.MODE_PRIVATE);
    }
}
