package com.airsim.phonecontrol;

import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.Base64;

/** Internal PCM client only. Never send a permit to a LAN, AVF, BLE or Relay peer. */
public final class HandsfreeHello {
    static final class StaleOwner extends java.io.IOException {
        private static final long serialVersionUID = 1L;
    }
    interface Issuer { String issue(String call, int localPort) throws Exception; }
    private static volatile Issuer issuer;
    private HandsfreeHello() {}

    static void install(Issuer value) { issuer = value; }

    public static byte[] duplex(Socket socket, String call) throws java.io.IOException {
        Issuer current = issuer;
        if (current != null && call != null && !call.isEmpty() && socket.getPort() == 7580
                && socket.getInetAddress() != null && socket.getInetAddress().isLoopbackAddress()) {
            try {
                String result = current.issue(call, socket.getLocalPort());
                if (result != null && result.length() == 64) {
                    byte[] proof = Base64.getDecoder().decode(result);
                    if (proof.length == 48) {
                        byte[] hello = "AIRSIMHF01\n".getBytes(StandardCharsets.US_ASCII);
                        byte[] request = java.util.Arrays.copyOf(hello, hello.length + proof.length);
                        System.arraycopy(proof, 0, request, hello.length, proof.length);
                        return request;
                    }
                }
            } catch (StaleOwner stale) {
                throw stale; // Never open the normal backend for a replacement call.
            } catch (Exception unavailable) {
                // No bytes sent yet. Older supervisors can only handle the normal PCM hello.
            }
        }
        return "AIRSIMPCM1\n".getBytes(StandardCharsets.US_ASCII);
    }
}
