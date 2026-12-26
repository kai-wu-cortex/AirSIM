package com.airsim.phonecontrol;

import java.net.Inet4Address;
import java.net.InetAddress;
import java.nio.ByteBuffer;
import java.util.List;
import java.util.Locale;
import java.util.UUID;

/** Public, short-lived locator only. A packet or its display tag never authorizes a pairing. */
final class NearbyPairingPacket {
    static final UUID SERVICE = UUID.fromString("7e57a110-cccf-4dbb-8f7c-65a9caad4f51");

    private NearbyPairingPacket() {}

    static String tag(String sessionID) {
        return sessionID.substring(0, 4).toUpperCase(Locale.ROOT);
    }

    static byte[] encode(String sessionID, int port, List<InetAddress> addresses) {
        if (port < 1 || port > 65535) throw new IllegalArgumentException("Invalid port");
        // Legacy scan response: 2 AD header bytes + 16-byte service UUID + 13 bytes.
        ByteBuffer data = ByteBuffer.allocate(13);
        data.put((byte) 1).putShort((short) port);
        InetAddress first = null;
        for (InetAddress address : addresses) {
            if (!(address instanceof Inet4Address) || !address.isSiteLocalAddress() || address.equals(first)) continue;
            data.put(address.getAddress());
            if (first != null) break;
            first = address;
        }
        if (first == null) return null;
        data.putShort(11, (short) Integer.parseInt(tag(sessionID), 16));
        return data.array();
    }
}
