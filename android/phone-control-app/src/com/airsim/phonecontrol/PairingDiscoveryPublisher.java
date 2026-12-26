package com.airsim.phonecontrol;

import java.io.IOException;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.HashMap;
import java.util.Map;
import javax.jmdns.JmDNS;
import javax.jmdns.ServiceInfo;

/** Public, expiring pairing discovery; never publishes the code or private keys. */
final class PairingDiscoveryPublisher implements AutoCloseable {
    private record Publisher(JmDNS dns, String network) {}
    private final Map<String, Publisher> publishers = new HashMap<>();
    private final Map<String, Long> retries = new HashMap<>();
    private final DiscoveryMulticastLease multicast = new DiscoveryMulticastLease();
    private volatile boolean closed;
    private boolean waitingForNetwork;
    // One interface can have several addresses. A window-local ordinal keeps names unique
    // without exposing IPs or deriving identity from OEM-provided interface names.
    private int nextPublisher;

    // Keep capabilities identical across Android NSD and all per-interface announcements.
    static Map<String, String> attributes(PairingSession session, boolean e2e) {
        Map<String, String> txt = new HashMap<>();
        txt.put("v", "1");
        txt.put("session", session.id());
        txt.put("pcid", "1");
        txt.put("key", PairingCrypto.base64URL(session.publicKey()));
        txt.put("expires", Long.toString(session.expiresAtMillis()));
        if (e2e) txt.put("e2e", "1");
        return txt;
    }

    void sync(android.content.Context context, int port, PairingSession session, boolean e2e) {
        if (expired(session)) { close(); return; }
        Map<String, String> hosts = new HashMap<>();
        try {
            Enumeration<NetworkInterface> interfaces = NetworkInterface.getNetworkInterfaces();
            while (interfaces != null && interfaces.hasMoreElements()) {
                NetworkInterface item = interfaces.nextElement();
                if (!item.isUp() || item.isLoopback()) continue;
                Enumeration<InetAddress> addresses = item.getInetAddresses();
                while (addresses.hasMoreElements()) {
                    InetAddress address = addresses.nextElement();
                    if (address instanceof Inet4Address
                            && VoWLANListenerPlan.isLocalInterface(item.getName(), address.getHostAddress()))
                        hosts.put(address.getHostAddress(), item.getName());
                }
            }
        } catch (IOException | RuntimeException error) {
            // A transient failure must not cancel future scans or withdraw healthy interfaces.
            BridgeLog.info("pairing_interface_scan_failed reason=" + error.getClass().getSimpleName());
            return;
        }
        syncInterfaces(context, port, session, e2e, hosts);
    }

    synchronized void syncInterfaces(android.content.Context context, int port, PairingSession session,
                                     boolean e2e, Map<String, String> hosts) {
        if (expired(session)) { close(); return; }
        if (hosts.isEmpty() && !waitingForNetwork) {
            BridgeLog.info("pairing_interface_discovery_waiting reason=no_wifi_or_hotspot");
        }
        waitingForNetwork = hosts.isEmpty();
        for (String old : new ArrayList<>(publishers.keySet())) {
            Publisher publisher = publishers.get(old);
            if (!publisher.network().equals(hosts.get(old))) {
                closeOne(publishers.remove(old).dns());
                BridgeLog.info("pairing_interface_discovery_stopped interface="
                        + VoWLANListenerPlan.interfaceLabel(publisher.network()));
            }
        }
        retries.keySet().retainAll(hosts.keySet());
        if (hosts.isEmpty()) multicast.close();
        else multicast.acquire(context);
        for (String host : hosts.keySet()) {
            if (expired(session)) { close(); return; }
            if (publishers.containsKey(host)) continue;
            if (android.os.SystemClock.elapsedRealtime() < retries.getOrDefault(host, 0L)) continue;
            String label = VoWLANListenerPlan.interfaceLabel(hosts.get(host));
            JmDNS pending = null;
            try {
                String suffix = session.id().substring(0, 8) + "-" + (++nextPublisher);
                pending = JmDNS.create(InetAddress.getByName(host), "airsim-pair-" + suffix);
                if (expired(session)) { close(); return; }
                pending.registerService(ServiceInfo.create("_airsim-pair._tcp.local.",
                        "AirSIM-Hotspot-" + suffix, port, 0, 0, attributes(session, e2e)));
                if (expired(session)) { close(); return; }
                publishers.put(host, new Publisher(pending, hosts.get(host)));
                pending = null;
                retries.remove(host);
                BridgeLog.info("pairing_interface_discovery_started interface=" + label + " provider=jmdns");
            } catch (IOException | RuntimeException error) {
                retries.put(host, android.os.SystemClock.elapsedRealtime() + 15_000);
                BridgeLog.info("pairing_interface_discovery_failed interface=" + label
                        + " reason=" + error.getClass().getSimpleName() + " retry_ms=15000");
            } finally {
                closeOne(pending);
            }
        }
    }

    private boolean expired(PairingSession session) {
        return closed || System.currentTimeMillis() >= session.expiresAtMillis();
    }

    private static void closeOne(JmDNS value) {
        if (value != null) try { value.close(); } catch (IOException | RuntimeException ignored) {}
    }

    // May be called by the expiry timer or UI while JmDNS blocks the discovery worker.
    void cancel() { closed = true; }

    @Override public synchronized void close() {
        cancel();
        for (Publisher value : publishers.values()) closeOne(value.dns());
        publishers.clear();
        retries.clear();
        multicast.close();
    }
}
