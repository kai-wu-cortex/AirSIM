package com.airsim.phonecontrol;

import java.net.Inet4Address;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.function.BiConsumer;
import java.util.function.Consumer;

/** One listener pair per local IP. Changing Bonjour priority never rebinds a live IP. */
final class VoWLANGatewaySet {
    enum Kind { HOTSPOT, WIFI, LAN, OVERLAY, LOOPBACK }

    record Address(Inet4Address ip, Kind kind) {
        String host() { return ip.getHostAddress(); }

        static Address local(String name, Inet4Address ip) {
            if (ip.isAnyLocalAddress() || ip.isLoopbackAddress() || ip.isMulticastAddress()) return null;
            String host = ip.getHostAddress();
            if (VoWLANNetworkPolicy.isOverlayInterface(name, host)) return new Address(ip, Kind.OVERLAY);
            if (!VoWLANNetworkPolicy.isVoWLANInterface(name, host)) return null;
            if (VoWLANNetworkPolicy.isHotspotInterface(name, host)) return new Address(ip, Kind.HOTSPOT);
            return new Address(ip, name.startsWith("wlan") ? Kind.WIFI : Kind.LAN);
        }
    }

    interface Gateway {
        int controlPort();
        int pcmPort();
        boolean ownsCall();
        void close();
        default boolean listening() { return controlPort() > 0 && pcmPort() > 0; }
    }

    interface Factory {
        Gateway open(Inet4Address ip) throws Exception;
    }

    record Endpoint(String host, int controlPort, int pcmPort) {
        void writeTo(String prefix, BiConsumer<String, String> write) {
            write.accept(prefix + "host", host);
            write.accept(prefix + "control_port", Integer.toString(controlPort));
            write.accept(prefix + "pcm_port", Integer.toString(pcmPort));
        }
    }

    /** A null primary means there is no LAN service to advertise. Never publish loopback. */
    record Announcement(Endpoint primary, Endpoint lan, Endpoint overlay) {
        void writeTo(BiConsumer<String, String> write) {
            if (primary == null) return;
            primary.writeTo("", write);
            if (lan != null) lan.writeTo("lan_", write);
            if (overlay != null) overlay.writeTo("alt_", write);
        }
    }

    private final DirectGatewayRoutes routes;
    private final Map<String, Gateway> active = new HashMap<>();

    VoWLANGatewaySet(DirectGatewayRoutes routes) { this.routes = routes; }

    boolean hasListeners() { return active.values().stream().anyMatch(Gateway::listening); }
    boolean hasCall() { return active.values().stream().anyMatch(Gateway::ownsCall); }

    private void remove(String host) {
        routes.remove(host);
        active.remove(host).close();
    }

    void stop() {
        for (String host : new ArrayList<>(active.keySet())) remove(host);
    }

    Announcement reconcile(List<Address> candidates, Factory factory, Consumer<String> lost,
                           BiConsumer<String, Exception> failed) {
        // Interface enumeration order can vary from poll to poll. Deduplicate aliases and
        // choose the same published endpoints for the same live set.
        Map<String, Address> wanted = new TreeMap<>();
        for (Address address : candidates) {
            wanted.merge(address.host(), address, (a, b) -> a.kind().compareTo(b.kind()) <= 0 ? a : b);
        }
        for (String host : new ArrayList<>(active.keySet())) {
            Gateway gateway = active.get(host);
            if (!wanted.containsKey(host)) {
                lost.accept(host);
                remove(host);
            } else if (!gateway.listening()) {
                // An accept socket can fail without killing an established media socket.
                routes.remove(host);
                if (!gateway.ownsCall()) remove(host);
            }
        }

        // Prefer the hotspot and Wi-Fi over custom LANs. Some vendors name the AP wlan1.
        List<Address> ordered = new ArrayList<>(wanted.values());
        ordered.sort(Comparator.comparing(Address::kind));
        Endpoint primary = null, lan = null, overlay = null;
        for (Address address : ordered) {
            String host = address.host();
            Gateway gateway = active.get(host);
            if (gateway == null) {
                try {
                    gateway = factory.open(address.ip());
                    routes.put(host, gateway.controlPort(), gateway.pcmPort());
                    active.put(host, gateway);
                } catch (Exception error) {
                    if (gateway != null) gateway.close();
                    failed.accept(host, error);
                    continue;
                }
            }
            if (!gateway.listening()) continue;
            Endpoint endpoint = new Endpoint(host, gateway.controlPort(), gateway.pcmPort());
            switch (address.kind()) {
                case HOTSPOT -> { if (primary == null) primary = endpoint; }
                case WIFI, LAN -> {
                    if (primary == null) primary = endpoint;
                    else if (lan == null) lan = endpoint;
                }
                case OVERLAY -> { if (overlay == null) overlay = endpoint; }
                case LOOPBACK -> { /* Only manual pairing through a local proxy. */ }
            }
        }
        return new Announcement(primary, lan, overlay);
    }
}
