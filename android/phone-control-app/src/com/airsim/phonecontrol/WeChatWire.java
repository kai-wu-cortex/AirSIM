package com.airsim.phonecontrol;

import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.util.Base64;
import javax.crypto.Cipher;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

/** One authenticated 20 ms frame per record. Directional keys scoped to both fresh nonces. */
final class WeChatWire {
    static final String PATH = "/api/wechat/audio";
    static final int PCM = 320, SEALED = PCM + 16;
    private static final String LABEL = "AirSIM-WeChat-v1/";
    private final SecretKeySpec outbound, inbound;
    private long sent, received;

    static byte[] claim(byte[] secret, String nonce, String code) {
        return VoWLANAuth.sign(secret, LABEL + "claim\n" + nonce + "\n" + code)
                .getBytes(StandardCharsets.US_ASCII);
    }

    WeChatWire(byte[] secret, String request, String challenge, boolean android) {
        String context = "\n" + request + "\n" + challenge;
        var down = key(secret, LABEL + "down" + context);
        var up = key(secret, LABEL + "up" + context);
        outbound = android ? down : up;
        inbound = android ? up : down;
    }

    private static SecretKeySpec key(byte[] secret, String purpose) {
        return new SecretKeySpec(Base64.getUrlDecoder().decode(VoWLANAuth.sign(secret, purpose)), "AES");
    }

    private static byte[] crypt(int mode, SecretKeySpec key, long counter, byte[] bytes)
            throws GeneralSecurityException {
        if (counter < 0 || bytes.length != (mode == Cipher.ENCRYPT_MODE ? PCM : SEALED))
            throw new GeneralSecurityException("invalid WeChat frame");
        byte[] nonce = ByteBuffer.allocate(12).putInt(0).putLong(counter).array();
        Cipher aes = Cipher.getInstance("AES/GCM/NoPadding");
        aes.init(mode, key, new GCMParameterSpec(128, nonce));
        return aes.doFinal(bytes);
    }

    byte[] seal(byte[] frame) throws GeneralSecurityException {
        return crypt(Cipher.ENCRYPT_MODE, outbound, sent++, frame);
    }

    byte[] open(byte[] frame) throws GeneralSecurityException {
        return crypt(Cipher.DECRYPT_MODE, inbound, received++, frame);
    }
}
