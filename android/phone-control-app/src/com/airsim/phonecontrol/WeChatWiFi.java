package com.airsim.phonecontrol;

import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.net.Socket;
import java.nio.ByteBuffer;

/** A stricter scope than the general VoWLAN gateway, which also accepts VPNs. */
final class WeChatWiFi {
    static boolean permits(Socket peer) {
        try {
            InetAddress local = peer.getLocalAddress();
            NetworkInterface link = NetworkInterface.getByInetAddress(local);
            if (link == null || !link.isUp()) return false;
            for (var address : link.getInterfaceAddresses()) {
                if (address.getAddress().equals(local))
                    return matches(link.getName(), local.getHostAddress(), peer.getInetAddress().getHostAddress(),
                            address.getNetworkPrefixLength());
            }
        } catch (Exception ignored) {}
        return false;
    }

    static boolean matches(String name, String local, String peer, int prefix) throws Exception {
        if (name == null || !name.matches("(wlan|swlan|ap)[0-9]+") || prefix < 8 || prefix > 30) return false;
        InetAddress a = InetAddress.getByName(local), b = InetAddress.getByName(peer);
        if (!(a instanceof Inet4Address) || !(b instanceof Inet4Address)
                || !a.isSiteLocalAddress() || !b.isSiteLocalAddress() || a.equals(b)) return false;
        int diff = ByteBuffer.wrap(a.getAddress()).getInt() ^ ByteBuffer.wrap(b.getAddress()).getInt();
        return diff >>> (32 - prefix) == 0;
    }
}
