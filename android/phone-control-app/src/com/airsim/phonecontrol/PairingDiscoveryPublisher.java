package com.airsim.phonecontrol;

import java.io.IOException;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import javax.jmdns.JmDNS;
import javax.jmdns.ServiceInfo;

/** Public, expiring pairing discovery; never publishes the code or private keys. */
final class PairingDiscoveryPublisher implements AutoCloseable {
    private final Map<String, JmDNS> publishers = new HashMap<>();
    private final Map<String, Long> retries = new HashMap<>();
    private boolean closed;
    private final DiscoveryMulticastLease multicast = new DiscoveryMulticastLease();

    synchronized void sync(android.content.Context context, int port, PairingSession session, boolean e2e) {
        if (closed) return;
        if (System.currentTimeMillis() >= session.expiresAtMillis()) { close(); return; }
        List<String> hosts = new ArrayList<>();
        try {
            Enumeration<NetworkInterface> interfaces = NetworkInterface.getNetworkInterfaces();
            while (interfaces.hasMoreElements()) {
                NetworkInterface item = interfaces.nextElement();
                if (!item.isUp() || item.isLoopback()) continue;
                Enumeration<InetAddress> addresses = item.getInetAddresses();
                while (addresses.hasMoreElements()) {
                    InetAddress address = addresses.nextElement();
                    if (address instanceof Inet4Address
                            && VoWLANListenerPlan.isLocalInterface(item.getName(), address.getHostAddress()))
                        hosts.add(address.getHostAddress());
                }
            }
        } catch (IOException error) {
            BridgeLog.error("pairing_interface_discovery_failed", error);
            return;
        }
        if (hosts.isEmpty()) multicast.close();
        else multicast.acquire(context);
        for (String old : new ArrayList<>(publishers.keySet())) {
            if (!hosts.contains(old)) closeOne(publishers.remove(old));
        }
        retries.keySet().retainAll(hosts);
        for (String host : hosts) {
            if (System.currentTimeMillis() >= session.expiresAtMillis()) { close(); return; }
            if (publishers.containsKey(host)) continue;
            long now = android.os.SystemClock.elapsedRealtime();
            if (now < retries.getOrDefault(host, 0L)) continue;
            retries.put(host, now + 15_000);
            JmDNS pending = null;
            try {
                pending = JmDNS.create(InetAddress.getByName(host),
                        "airsim-pair-" + session.id().substring(0, 8) + "-" + host.replace('.', '-'));
                Map<String, String> txt = new HashMap<>();
                txt.put("v", "1");
                txt.put("session", session.id());
                txt.put("key", PairingCrypto.base64URL(session.publicKey()));
                txt.put("expires", Long.toString(session.expiresAtMillis()));
                if (e2e) txt.put("e2e", "1");
                pending.registerService(ServiceInfo.create("_airsim-pair._tcp.local.",
                        "AirSIM-Hotspot-" + session.id().substring(0, 8), port, 0, 0, txt));
                publishers.put(host, pending);
                retries.remove(host);
                BridgeLog.info("pairing_interface_discovery_started host=" + host + " port=" + port);
            } catch (IOException | RuntimeException error) {
                closeOne(pending);
                BridgeLog.error("pairing_interface_discovery_failed", error);
            }
        }
    }

    private static void closeOne(JmDNS value) {
        if (value != null) try { value.close(); } catch (IOException | RuntimeException ignored) {}
    }

    @Override public synchronized void close() {
        closed = true;
        for (JmDNS value : publishers.values()) closeOne(value);
        publishers.clear();
        retries.clear();
        multicast.close();
    }
}
