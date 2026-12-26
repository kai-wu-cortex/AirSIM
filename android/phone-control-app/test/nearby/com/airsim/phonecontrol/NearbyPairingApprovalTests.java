package com.airsim.phonecontrol;

import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.function.Consumer;

public final class NearbyPairingApprovalTests implements NearbyPairingApproval.Prompt {
    private static final String SESSION = "abcd0000-0001-4000-8000-000000000002";
    private static final String PEER = "192.168.1.2/192.168.1.4";
    private long now;
    private int prompts;
    private int dismissed;
    private Consumer<Boolean> decision;
    private String digits;
    private final NearbyPairingApproval approvals = new NearbyPairingApproval(() -> now, this);

    public void show(String value, Consumer<Boolean> respond) {
        prompts++;
        decision = respond;
        digits = value;
    }
    public void dismiss() { dismissed++; }

    public static void main(String[] args) throws Exception {
        new NearbyPairingApprovalTests().complete();
        new NearbyPairingApprovalTests().cancelAndExpire();
        new NearbyPairingApprovalTests().limitAttempts();
        check("414220".equals(NearbyPairingApproval.comparison(bytes(0), SESSION, bytes(32), bytes(64))));
        System.out.println("Nearby pairing approval tests passed");
    }

    private void complete() throws Exception {
        PairingCrypto.KeyMaterial client = PairingCrypto.generateKeyMaterial();
        byte[] commitment = MessageDigest.getInstance("SHA-256").digest(client.publicRaw);
        check(approvals.begin(PEER, SESSION, commitment) == null);
        approvals.setEnabled(true);
        byte[] server = approvals.begin(PEER, SESSION, commitment);
        check(server.length == 32 && approvals.begin(PEER, SESSION, commitment) == null);
        check("rejected".equals(approvals.check("other", SESSION, client.publicRaw)));
        check("rejected".equals(approvals.check(PEER, "other", client.publicRaw)));
        check("rejected".equals(approvals.check(PEER, SESSION, bytes(0))));
        check(prompts == 0);
        check("waiting".equals(approvals.check(PEER, SESSION, client.publicRaw)));
        check("waiting".equals(approvals.check(PEER, SESSION, client.publicRaw)));
        check(prompts == 1);
        byte[] shared = PairingCrypto.sharedSecret(client.privateRaw, server);
        String shown = NearbyPairingApproval.comparison(shared, SESSION, server, client.publicRaw);
        check(shown.equals(digits) && shown.matches("[0-9]{6}"));
        byte[] sealed = PairingCrypto.seal(bytes(96), PairingCrypto.deriveKey(shared, SESSION, shown), SESSION);
        denied(PEER, client.publicRaw, sealed);
        decision.accept(true);
        check("approved".equals(approvals.check(PEER, SESSION, client.publicRaw)));
        denied("other", client.publicRaw, sealed);
        denied(PEER, bytes(0), sealed);
        check(Arrays.equals(bytes(96), approvals.claim(PEER, SESSION, client.publicRaw, sealed)));
        denied(PEER, client.publicRaw, sealed);
    }

    private void cancelAndExpire() throws Exception {
        approvals.setEnabled(true);
        byte[] client = PairingCrypto.generateKeyMaterial().publicRaw;
        byte[] commitment = MessageDigest.getInstance("SHA-256").digest(client);
        approvals.begin(PEER, SESSION, commitment);
        approvals.check(PEER, SESSION, client);
        Consumer<Boolean> stale = decision;
        approvals.setEnabled(false);
        check(dismissed == 1);
        approvals.setEnabled(true);
        approvals.begin(PEER, SESSION, commitment);
        approvals.check(PEER, SESSION, client);
        stale.accept(true);
        check("waiting".equals(approvals.check(PEER, SESSION, client)));
        decision.accept(false);
        check("rejected".equals(approvals.check(PEER, SESSION, client)));
        approvals.begin(PEER, SESSION, commitment);
        approvals.check(PEER, SESSION, client);
        now += 45_000;
        decision.accept(true);
        check("rejected".equals(approvals.check(PEER, SESSION, client)));
        approvals.begin(PEER, SESSION, commitment);
        approvals.check(PEER, SESSION, client);
        decision.accept(true);
        approvals.cancel(PEER, SESSION, client);
        check("rejected".equals(approvals.check(PEER, SESSION, client)));
        approvals.begin(PEER, SESSION, commitment);
        approvals.check(PEER, SESSION, client);
        decision.accept(true);
        now += 45_000;
        check("rejected".equals(approvals.check(PEER, SESSION, client)));
    }

    private void limitAttempts() throws Exception {
        approvals.setEnabled(true);
        check(approvals.begin(PEER, SESSION, new byte[1]) == null);
        for (int i = 0; i < 5; i++) {
            check(approvals.begin(PEER, SESSION, bytes(32)) != null);
            now += 8_000;
        }
        check(approvals.begin(PEER, SESSION, bytes(32)) == null);
    }

    private void denied(String peer, byte[] client, byte[] payload) throws Exception {
        try {
            approvals.claim(peer, SESSION, client, payload);
            throw new AssertionError("Missing or stale authorization accepted");
        } catch (GeneralSecurityException expected) { /* no approval */ }
    }

    private static byte[] bytes(int offset) {
        byte[] data = new byte[32];
        for (int i = 0; i < data.length; i++) data[i] = (byte) (offset + i);
        return data;
    }

    private static void check(boolean condition) {
        if (!condition) throw new AssertionError();
    }
}
