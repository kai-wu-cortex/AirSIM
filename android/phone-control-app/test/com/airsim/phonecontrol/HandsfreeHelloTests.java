package com.airsim.phonecontrol;

import java.net.InetAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;

public final class HandsfreeHelloTests {
    static int checks;
    static void check(boolean condition) {
        if (!condition) throw new AssertionError("hello check " + checks);
        checks++;
    }
    static class Peer extends Socket {
        boolean local = true;
        int port = 7580;
        public int getPort() { return port; }
        public int getLocalPort() { return 34567; }
        public InetAddress getInetAddress() { return local ? InetAddress.getLoopbackAddress() : null; }
    }
    static boolean normal(Socket s, String id) throws Exception {
        return new String(HandsfreeHello.duplex(s,id),StandardCharsets.US_ASCII).equals("AIRSIMPCM1\n");
    }
    public static void main(String[] args) throws Exception {
        check(PrivilegedBridgeProtocol.daemonVersion(150) != 150);
        check(PrivilegedBridgeProtocol.daemonVersion(150) != PrivilegedBridgeProtocol.daemonVersion(151));
        check(PrivilegedBridgeProtocol.daemonVersion(Integer.MAX_VALUE) > 0);
        Peer peer = new Peer();
        check(normal(peer,"id"));
        int[] requests = {0};
        HandsfreeHello.install((id,port) -> {
            requests[0]++;
            check("id".equals(id) && port == 34567);
            return java.util.Base64.getEncoder().encodeToString(new byte[48]);
        });
        check(normal(peer,null) && normal(peer,""));
        peer.port=7593;
        check(normal(peer,"id"));
        peer.port=7580; peer.local=false;
        check(normal(peer,"id") && requests[0]==0);
        peer.local=true;
        byte[] request = HandsfreeHello.duplex(peer,"id");
        check(requests[0]==1 && request.length==59 &&
                new String(request,0,11,StandardCharsets.US_ASCII).equals("AIRSIMHF01\n"));
        check(HandsfreeHello.Route.supportsMixed(34, true, "RMX3888", false));
        check(HandsfreeHello.Route.supportsMixed(33, true, "rmx3888", false));
        check(!HandsfreeHello.Route.supportsMixed(32, true, "RMX3888", true));
        check(!HandsfreeHello.Route.supportsMixed(34, false, "RMX3888", true));
        check(!HandsfreeHello.Route.supportsMixed(31, true, "M2004J19C", true));
        check(!HandsfreeHello.Route.supportsMixed(34, true, "unknown", true));
        check(!HandsfreeHello.Route.supportsMixed(36, true, "SM-F766U", false));
        check(HandsfreeHello.Route.supportsMixed(36, true, "SM-F766U", true));
        for (int mask = 0; mask < 8; mask++) {
            var route = HandsfreeHello.Route.select((mask & 1) != 0, (mask & 2) != 0, (mask & 4) != 0);
            check(route == (mask == 7 ? HandsfreeHello.Route.MIXED : HandsfreeHello.Route.SYSTEM));
        }
        byte[] permit = new byte[48];
        java.util.Arrays.fill(permit, (byte) 42);
        for (var route : new HandsfreeHello.Route[]{HandsfreeHello.Route.ADAPTIVE, HandsfreeHello.Route.ADAPTIVE_REDIRECT}) {
            HandsfreeHello.install((id,port) -> {
                check(port == -34567);
                return java.util.Base64.getEncoder().encodeToString(permit);
            }, () -> route, () -> 130);
            byte[] local = HandsfreeHello.duplex(peer,"id");
            check(local.length == 60 && (local[59] & 255) == 130);
            check(new String(local,0,11,StandardCharsets.US_ASCII).equals(route.header));
            check(java.util.Arrays.equals(java.util.Arrays.copyOfRange(local,11,59),permit));
            peer.local = false;
            check(normal(peer,"id"));
            peer.local = true;
        }
        HandsfreeHello.install((id,port) -> { throw new IllegalArgumentException("legacy supervisor"); },
                () -> HandsfreeHello.Route.ADAPTIVE, () -> 1);
        check(normal(peer, "id"));
        boolean[] mixed = {true};
        HandsfreeHello.install((id,port) -> java.util.Base64.getEncoder().encodeToString(permit),
                () -> mixed[0] ? HandsfreeHello.Route.MIXED : HandsfreeHello.Route.SYSTEM);
        request = HandsfreeHello.duplex(peer,"id");
        check(request.length == 59 && new String(request,0,11,StandardCharsets.US_ASCII).equals("AIRSIMHF03\n"));
        check(java.util.Arrays.equals(java.util.Arrays.copyOfRange(request,11,59),permit));
        peer.local=false;
        check(normal(peer,"id"));
        peer.local=true;
        check(normal(peer,""));
        mixed[0] = false;
        check(new String(HandsfreeHello.duplex(peer,"id"),0,11,StandardCharsets.US_ASCII).equals("AIRSIMHF01\n"));
        HandsfreeHello.install((id,port) -> "unsupported", () -> HandsfreeHello.Route.MIXED);
        check(normal(peer,"id"));
        HandsfreeHello.install((id,port) -> { throw new HandsfreeHello.StaleOwner(); },
                () -> HandsfreeHello.Route.MIXED);
        try { HandsfreeHello.duplex(peer,"id"); throw new AssertionError("stale mixed call accepted"); }
        catch (HandsfreeHello.StaleOwner expected) { checks++; }
        HandsfreeHello.install((id,port) -> "unsupported");
        check(normal(peer,"id"));
        HandsfreeHello.install((id,port) -> { throw new HandsfreeHello.StaleOwner(); });
        try { HandsfreeHello.duplex(peer,"id"); throw new AssertionError("obsolete call accepted"); }
        catch (HandsfreeHello.StaleOwner expected) { checks++; }
        HandsfreeHello.install(null);
        System.out.println("HandsfreeHelloTests passed: "+checks+" checks");
    }
}
