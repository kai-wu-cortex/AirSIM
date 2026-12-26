package com.airsim.phonecontrol;

import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.Locale;
import java.util.function.Consumer;
import java.util.function.LongSupplier;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

/** One foreground comparison at a time. A BLE locator is never a credential. */
final class NearbyPairingApproval {
    interface Prompt {
        void show(String digits, Consumer<Boolean> decision);
        void dismiss();
    }

    private final LongSupplier elapsed;
    private final Prompt prompt;
    private boolean enabled;
    private int attempts;
    private Request pending;

    private static final class Request {
        final String peer;
        final String session;
        final byte[] commitment;
        final PairingCrypto.KeyMaterial key;
        long deadline;
        byte[] client;
        String digits;
        boolean approved;

        Request(String peer, String session, byte[] commitment, long now) throws GeneralSecurityException {
            this.peer = peer;
            this.session = session;
            this.commitment = commitment.clone();
            // Generate only after the iPhone has committed to one public key.
            key = PairingCrypto.generateKeyMaterial();
            deadline = now + 8_000;
        }
    }

    NearbyPairingApproval(LongSupplier elapsed, Prompt prompt) {
        this.elapsed = elapsed;
        this.prompt = prompt;
    }

    synchronized void setEnabled(boolean value) {
        enabled = value;
        if (!value) clear();
    }

    synchronized boolean enabled() { return enabled; }

    synchronized byte[] begin(String peer, String session, byte[] commitment) throws GeneralSecurityException {
        expire();
        if (!enabled || commitment.length != 32 || pending != null || attempts >= 5) return null;
        attempts++;
        pending = new Request(peer, session, commitment, elapsed.getAsLong());
        return pending.key.publicRaw.clone();
    }

    synchronized String check(String peer, String session, byte[] client) throws GeneralSecurityException {
        expire();
        Request r = pending;
        if (!matches(r, peer, session, client)) return "rejected";
        if (r.client == null) {
            byte[] shared = PairingCrypto.sharedSecret(r.key.privateRaw, client);
            try { r.digits = comparison(shared, session, r.key.publicRaw, client); }
            finally { Arrays.fill(shared, (byte) 0); }
            r.client = client.clone();
            r.deadline = elapsed.getAsLong() + 45_000;
            prompt.show(r.digits, allow -> decide(r, Boolean.TRUE.equals(allow)));
        }
        if (r != pending) return "rejected";
        return r.approved ? "approved" : "waiting";
    }

    private boolean matches(Request r, String peer, String session, byte[] client) throws GeneralSecurityException {
        return enabled && r != null && r.peer.equals(peer) && r.session.equals(session) && client.length == 32
                && (r.client != null ? MessageDigest.isEqual(r.client, client)
                : MessageDigest.isEqual(r.commitment, MessageDigest.getInstance("SHA-256").digest(client)));
    }

    private synchronized void decide(Request request, boolean allow) {
        expire();
        if (request != pending || request.approved) return;
        if (allow) request.approved = true;
        else clear();
    }

    synchronized void cancel(String peer, String session, byte[] client) throws GeneralSecurityException {
        if (matches(pending, peer, session, client)) clear();
    }

    synchronized void expire() {
        if (pending != null && elapsed.getAsLong() >= pending.deadline) clear();
    }

    private void clear() {
        Request r = pending;
        pending = null;
        if (r == null) return;
        Arrays.fill(r.key.privateRaw, (byte) 0);
        if (r.client != null && !r.approved) prompt.dismiss();
    }

    synchronized byte[] claim(String peer, String session, byte[] client, byte[] payload)
            throws GeneralSecurityException {
        expire();
        Request r = pending;
        if (!matches(r, peer, session, client) || !r.approved) {
            throw new GeneralSecurityException("Nearby pairing not confirmed");
        }
        byte[] shared = PairingCrypto.sharedSecret(r.key.privateRaw, client);
        try {
            byte[] key = PairingCrypto.deriveKey(shared, session, r.digits);
            try { return PairingCrypto.open(payload, key, session); }
            finally { Arrays.fill(key, (byte) 0); }
        } finally {
            Arrays.fill(shared, (byte) 0);
            clear();
        }
    }

    static String comparison(byte[] shared, String session, byte[] server, byte[] client)
            throws GeneralSecurityException {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(shared, "HmacSHA256"));
        mac.update(("AirSIMNearby/v1:" + session).getBytes(StandardCharsets.UTF_8));
        mac.update(server);
        byte[] digest = mac.doFinal(client);
        long value = 0;
        for (int i = 0; i < 4; i++) value = (value << 8) | (digest[i] & 255L);
        return String.format(Locale.ROOT, "%06d", value % 1_000_000);
    }
}
