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
        for (boolean compatible : new boolean[]{false, true}) {
            check(HandsfreeHello.Route.select("other",true,compatible)==HandsfreeHello.Route.SYSTEM);
            check(HandsfreeHello.Route.select("RMX3888",false,compatible)==HandsfreeHello.Route.SYSTEM);
            HandsfreeHello.install((id,port) -> java.util.Base64.getEncoder().encodeToString(new byte[48]),
                    () -> HandsfreeHello.Route.select("RMX3888",true,compatible));
            byte[] test = HandsfreeHello.duplex(peer,"id");
            check(test.length==59 && new String(test,0,11,StandardCharsets.US_ASCII)
                    .equals(compatible ? "AIRSIMHF03\n" : "AIRSIMHF02\n"));
            peer.local=false;
            check(normal(peer,"id"));
            peer.local=true;
            HandsfreeHello.install((id,port) -> "", () -> HandsfreeHello.Route.select("RMX3888",true,compatible));
            check(normal(peer,"id"));
        }
        HandsfreeHello.install((id,port) -> "unsupported");
        check(normal(peer,"id"));
        HandsfreeHello.install((id,port) -> { throw new HandsfreeHello.StaleOwner(); });
        try { HandsfreeHello.duplex(peer,"id"); throw new AssertionError("obsolete call accepted"); }
        catch (HandsfreeHello.StaleOwner expected) { checks++; }
        HandsfreeHello.install(null);
        System.out.println("HandsfreeHelloTests passed: "+checks+" checks");
    }
}
