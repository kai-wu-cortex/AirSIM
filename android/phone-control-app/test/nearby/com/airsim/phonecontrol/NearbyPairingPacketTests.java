package com.airsim.phonecontrol;

import java.net.InetAddress;
import java.util.HexFormat;
import java.util.List;

public final class NearbyPairingPacketTests {
    private static final String SESSION = "abcd1357-9a12-4c56-bca4-e1ed0dc76e91";

    private static void check(boolean value) {
        if (!value) throw new AssertionError();
    }

    public static void main(String[] args) throws Exception {
        check(NearbyPairingPacket.SERVICE.toString().equals("7e57a110-cccf-4dbb-8f7c-65a9caad4f51"));
        check(NearbyPairingPacket.tag(SESSION).equals("ABCD"));
        InetAddress wifi = InetAddress.getByName("192.168.1.4");
        InetAddress hotspot = InetAddress.getByName("192.168.43.1");
        InetAddress lan = InetAddress.getByName("10.2.3.4");
        InetAddress publicAddress = InetAddress.getByName("203.0.113.1");
        byte[] payload = NearbyPairingPacket.encode(SESSION, 7600, List.of(wifi, hotspot));
        // Shared Core Bluetooth fixture. The UUID + AD header take the other 18 bytes.
        check(HexFormat.of().formatHex(payload).equals("011db0c0a80104c0a82b01abcd"));
        check(payload.length + 18 == 31);
        byte[] repeated = NearbyPairingPacket.encode(SESSION, 7600, List.of(publicAddress, wifi, wifi, hotspot, lan));
        check(java.util.Arrays.equals(payload, repeated));
        byte[] single = NearbyPairingPacket.encode(SESSION, 65535, List.of(lan));
        check(HexFormat.of().formatHex(single).equals("01ffff0a02030400000000abcd"));
        check(NearbyPairingPacket.encode(SESSION, 1, List.of()) == null);
        check(NearbyPairingPacket.encode(SESSION, 7600, List.of(publicAddress, InetAddress.getByName("127.0.0.1"),
                InetAddress.getByName("100.64.1.2"), InetAddress.getByName("fe80::1"),
                InetAddress.getByName("169.254.3.2"))) == null);
        for (int bad : new int[]{-1, 0, 65536}) {
            try {
                NearbyPairingPacket.encode(SESSION, bad, List.of(wifi));
                throw new AssertionError("accepted invalid port");
            } catch (IllegalArgumentException expected) { }
        }
        System.out.println("Nearby pairing locator tests passed");
    }
}
