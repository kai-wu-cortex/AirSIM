package com.airsim.phonecontrol;

import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;

/** Use only the ports of live gateway pairs. Gateway ownership remains in VoWLANGatewaySet. */
final class VoWLANListenerPlan {
    private VoWLANListenerPlan() {}

    // Never log arbitrary OEM-provided interface names or concrete network addresses.
    static String interfaceLabel(String name) {
        return name != null && name.matches("(wlan|swlan|ap|eth|tun|tailscale|lo)[0-9]{0,2}") ? name : "other";
    }

    static String interfaceForHost(String host) {
        try {
            var item = java.net.NetworkInterface.getByInetAddress(java.net.InetAddress.getByName(host));
            if (item != null) return interfaceLabel(item.getName());
        } catch (java.io.IOException | RuntimeException ignored) {}
        return "unknown";
    }

    static boolean isLocalInterface(String name, String host) {
        return name != null
                && (name.startsWith("wlan") || name.startsWith("swlan") || name.startsWith("ap"))
                && VoWLANNetworkPolicy.isVoWLANInterface(name, host);
    }

    static Map<String, DirectGatewayRoutes.Ports> liveRoutes(
            List<VoWLANGatewaySet.Address> candidates, DirectGatewayRoutes routes) {
        Map<String, DirectGatewayRoutes.Ports> live = new TreeMap<>();
        for (var address : candidates) {
            if (address.kind() != VoWLANGatewaySet.Kind.HOTSPOT
                    && address.kind() != VoWLANGatewaySet.Kind.WIFI) continue;
            var ports = routes.forHost(address.host());
            if (ports != null) live.put(address.host(), ports);
        }
        return Map.copyOf(live);
    }

    // System NSD most often reaches the upstream Wi-Fi. Give it that endpoint
    // first, while retaining the AP and overlay fields used by newer iOS clients.
    static VoWLANGatewaySet.Announcement systemAnnouncement(
            VoWLANGatewaySet.Announcement original, Map<String, DirectGatewayRoutes.Ports> live,
            Set<String> clients) {
        if (original.primary() == null || clients.isEmpty()) return original;
        String host = live.keySet().stream().filter(clients::contains).min(String::compareTo).orElse(null);
        if (host == null || host.equals(original.primary().host())) return original;
        var ports = live.get(host);
        var primary = new VoWLANGatewaySet.Endpoint(host, ports.controlPort(), ports.pcmPort());
        return new VoWLANGatewaySet.Announcement(primary, original.primary(), original.overlay());
    }
}
