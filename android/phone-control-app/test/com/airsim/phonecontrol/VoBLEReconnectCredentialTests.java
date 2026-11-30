package com.airsim.phonecontrol;

import com.airsim.phonecontrol.voble.*;
import java.util.*;

/** Real crypto/store regression: a lost ready indication must not destroy pairing. */
public final class VoBLEReconnectCredentialTests {
    private static final String ID = "reconnect-fixture";
    private static final long NOW = 1_000_000L;
    private static final byte[] ORIGINAL = new byte[32];
    private static final class Backend implements VoBLECredentialStore.ProtectedBackend {
        final Map<String, String> values = new HashMap<>();
        public String load(String key) { return values.get(key); }
        public void save(String key, String value) { values.put(key, value); }
        public void remove(String key) { values.remove(key); }
    }
    public static final class PreferencesContext {
        public final android.content.SharedPreferences preferences = new android.content.SharedPreferences();
        public android.content.SharedPreferences getSharedPreferences(String name, int mode) { return preferences; }
    }
    private static VoBLEPairingManager.PairingMaterial reconnect(VoBLEPairingManager manager, byte[] key) throws Exception {
        var challenge = manager.begin(ID, NOW);
        var iphone = PairingCrypto.generateKeyMaterial();
        byte[] nonce = new byte[32];
        Arrays.fill(nonce, (byte) 7);
        var transcript = new VoBLEPairingManager.Transcript(ID, challenge.androidPublicKey(),
                iphone.publicRaw, challenge.androidNonce(), nonce);
        return manager.confirmReconnect(challenge.id(), iphone.publicRaw, nonce,
                VoBLEPairingManager.reconnectTag(key, transcript), NOW);
    }
    private static void check(boolean value, String message) {
        if (!value) throw new AssertionError(message);
    }
    private static void reject(VoBLEPairingManager manager, byte[] key) throws Exception {
        try { reconnect(manager, key); throw new AssertionError("Unproven/revoked key was accepted"); }
        catch (java.security.GeneralSecurityException expected) { }
    }
    public static void main(String[] args) throws Exception {
        var backend = new Backend();
        var store = new VoBLECredentialStore(backend);
        store.save(ID, ORIGINAL);
        var manager = new VoBLEPairingManager(store);
        reconnect(manager, ORIGINAL); // Android changed key, but iPhone never received ready.
        // Simulate process death, then returning home and retrying with iPhone's original key.
        manager = new VoBLEPairingManager(new VoBLECredentialStore(backend));
        var lost = reconnect(manager, ORIGINAL);
        var received = reconnect(manager, ORIGINAL); // Repeated lost indications must remain recoverable.
        check(Arrays.equals(store.loadPrevious(ID), ORIGINAL), "Retain the proven key, not an unreceived intermediate key");
        reject(manager, lost.pairingKey());
        reject(manager, new byte[]{1});
        check(Arrays.equals(store.load(ID), received.pairingKey()), "Rejected proofs must not replace the active key");

        var recovery = manager.begin(ID, NOW);
        check(VoBLEPairingManager.authenticateTag(
                addressMessage(recovery), manager.addressRecoveryProof(recovery), received.pairingKey()), "Current address proof");
        check(VoBLEPairingManager.authenticateTag(
                addressMessage(recovery), manager.previousAddressRecoveryProof(recovery), ORIGINAL), "Lost-ready address proof");

        byte[] session = new byte[16], nonce = new byte[12], payload = new byte[]{1, 2, 3};
        Arrays.fill(nonce, (byte) 1);
        check(!manager.authenticate(ID, session, "call", 1, nonce, NOW, payload, new byte[16], NOW), "Forged control rejected");
        check(store.loadPrevious(ID) != null, "Invalid control must not acknowledge key rotation");
        byte[] stale = manager.signSessionMessage(ID, session, "call", 1, nonce, NOW - 60_000, payload);
        check(!manager.authenticate(ID, session, "call", 1, nonce, NOW - 60_000, payload, stale, NOW), "Stale control rejected");
        check(store.loadPrevious(ID) != null, "Stale control must not acknowledge key rotation");
        byte[] tag = manager.signSessionMessage(ID, session, "call", 1, nonce, NOW, payload);
        check(manager.authenticate(ID, session, "call", 1, nonce, NOW, payload, tag, NOW), "Fresh control accepted");
        check(store.loadPrevious(ID) == null, "Receipt of the new key retires the fallback");
        check(!manager.authenticate(ID, session, "call", 1, nonce, NOW, payload, tag, NOW), "Replay rejected");
        reject(manager, ORIGINAL);
        check(manager.previousAddressRecoveryProof(manager.begin(ID, NOW)) == null, "No retired-key proof");

        // iPhone saved ready, but Android restarted before the first control packet.
        var next = reconnect(manager, received.pairingKey());
        manager = new VoBLEPairingManager(new VoBLECredentialStore(backend));
        reconnect(manager, next.pairingKey());
        manager.revoke(ID);
        check(!store.hasCredential(ID) && store.loadPrevious(ID) == null, "Forget removes both keys");
        reject(manager, next.pairingKey());

        // Older clients keep using the original active-key format. A downgrade
        // that replaces that key must invalidate unrelated fallback metadata.
        store.stageReconnect(ID, next.pairingKey(), ORIGINAL);
        byte[] other = new byte[32]; Arrays.fill(other, (byte) 99);
        backend.save("voble.peer." + ID, Base64.getUrlEncoder().withoutPadding().encodeToString(other));
        check(store.loadPrevious(ID) == null, "Stale metadata cannot revive an older credential");
        // Exercise the production reflection/atomic commit path, not only the in-memory backend.
        var context = new PreferencesContext();
        var persisted = VoBLECredentialStore.androidPrivatePreferences(context);
        persisted.save(ID, ORIGINAL);
        reconnect(new VoBLEPairingManager(persisted), ORIGINAL);
        var reopened = VoBLECredentialStore.androidPrivatePreferences(context);
        check(Arrays.equals(reopened.loadPrevious(ID), ORIGINAL), "Both keys persisted in the preferences transaction");
        reconnect(new VoBLEPairingManager(reopened), ORIGINAL);
        reopened.revoke(ID);
        check(!persisted.hasCredential(ID) && persisted.loadPrevious(ID) == null, "Atomic preferences revoke");
        System.out.println("PASS: lost ready/repeated loss/restart, current+previous proofs, invalid/stale/replayed control, key retirement, revoke, legacy format");
    }

    private static byte[] addressMessage(VoBLEPairingManager.Challenge c) throws Exception {
        // Verify the exact public transcript, not just that a proof is non-null.
        var out = new java.io.ByteArrayOutputStream();
        out.write(("AirSIM/VoBLE/v1/address-recovery/" + c.id()).getBytes(java.nio.charset.StandardCharsets.UTF_8));
        out.write(new VoBLEPairingManager.Transcript(c.androidIdentity(), c.androidPublicKey(),
                new byte[32], c.androidNonce(), new byte[32]).encoded());
        return out.toByteArray();
    }
}
