package com.airsim.bridge;

import java.nio.ByteBuffer;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

/** Short-lived proof from the app's private supervisor. The PCM child accepts a
 * proof only on the matching loopback connection, once per increasing serial.
 * Each new child gets a fresh key over stdin, never argv, logs or the network. */
public final class HandsfreePermit {
    public static final int KEY_SIZE = 32;
    static final int SIZE = 48;
    private static final long TTL_MS = 3000;
    private final SecretKeySpec key;
    private long serial;

    public HandsfreePermit(byte[] secret) {
        if (secret.length != KEY_SIZE) throw new IllegalArgumentException();
        key = new SecretKeySpec(secret, "HmacSHA256");
    }

    private byte[] signature(int port, long id, long time) throws GeneralSecurityException {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(key);
        return mac.doFinal(ByteBuffer.allocate(20).putInt(port).putLong(id).putLong(time).array());
    }

    public synchronized byte[] issue(int port, long now) throws GeneralSecurityException {
        if (port <= 0 || port > 65535) throw new IllegalArgumentException();
        long id = ++serial;
        return ByteBuffer.allocate(SIZE).putLong(id).putLong(now).put(signature(port, id, now)).array();
    }

    synchronized boolean consume(int port, long now, byte[] proof) {
        if (proof.length != SIZE || port <= 0 || port > 65535) return false;
        ByteBuffer buffer = ByteBuffer.wrap(proof);
        long id = buffer.getLong(), time = buffer.getLong();
        if (id <= serial || time < 0 || time > now || now - time > TTL_MS) return false;
        byte[] actual = new byte[32];
        buffer.get(actual);
        try {
            if (!MessageDigest.isEqual(signature(port, id, time), actual)) return false;
        } catch (GeneralSecurityException denied) { return false; }
        serial = id;
        return true;
    }
}
