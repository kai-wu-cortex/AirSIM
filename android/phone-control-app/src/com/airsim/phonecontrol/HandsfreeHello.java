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
    enum Route {
        ADAPTIVE("AIRSIMAD01\n"), ADAPTIVE_REDIRECT("AIRSIMAD02\n"),
        SYSTEM("AIRSIMHF01\n"), MIXED("AIRSIMHF03\n");
        final String header;
        Route(String header) { this.header = header; }

        static boolean supportsMixed(int sdk, boolean standalone, String model, boolean debug) {
            return standalone && sdk >= 33 && ("RMX3888".equalsIgnoreCase(model)
                    || (debug && "SM-F766U".equalsIgnoreCase(model)));
        }

        static Route select(boolean supported, boolean handsfree, boolean optedIn) {
            return supported && handsfree && optedIn ? MIXED : SYSTEM;
        }
    }
    private record Config(Issuer issuer, java.util.function.Supplier<Route> route, java.util.function.IntSupplier hint) {}
    private static volatile Config config;
    private HandsfreeHello() {}

    static void install(Issuer value) { install(value, () -> Route.SYSTEM); }
    static void install(Issuer value, java.util.function.Supplier<Route> route) {
        install(value, route, () -> 0);
    }

    static void install(Issuer value, java.util.function.Supplier<Route> route, java.util.function.IntSupplier hint) {
        config = value == null ? null : new Config(value, route, hint);
    }

    public static byte[] duplex(Socket socket, String call) throws java.io.IOException {
        Config current = config;
        if (current != null && call != null && !call.isEmpty() && socket.getPort() == 7580
                && socket.getInetAddress() != null && socket.getInetAddress().isLoopbackAddress()) {
            try {
                Route route = current.route().get();
                boolean adaptive = route == Route.ADAPTIVE || route == Route.ADAPTIVE_REDIRECT;
                // A negative port in the private supervisor request negotiates adaptive support.
                // A pre-upgrade supervisor rejects it before any bytes reach its older child.
                int port = socket.getLocalPort();
                if (port <= 0 || port > 65535) throw new java.io.IOException("invalid local audio endpoint");
                String result = current.issuer().issue(call, adaptive ? -port : port);
                if (result != null && result.length() == 64) {
                    byte[] proof = Base64.getDecoder().decode(result);
                    if (proof.length == 48) {
                        byte[] hello = route.header.getBytes(StandardCharsets.US_ASCII);
                        byte[] request = java.util.Arrays.copyOf(hello, hello.length + proof.length + (adaptive ? 1 : 0));
                        System.arraycopy(proof, 0, request, hello.length, proof.length);
                        if (adaptive) request[request.length - 1] = (byte) current.hint().getAsInt();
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
