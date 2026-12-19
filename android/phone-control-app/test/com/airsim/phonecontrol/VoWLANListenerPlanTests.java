package com.airsim.phonecontrol;

import java.util.List;

public final class VoWLANListenerPlanTests {
    private static int checks;
    public static void main(String[] args) throws Exception {
        String wifi = "192.168.1.7", hotspot = "192.168.124.126";
        check(VoWLANListenerPlan.isLocalInterface("wlan0", wifi), "Wi-Fi is eligible");
        check(VoWLANListenerPlan.isLocalInterface("wlan2", hotspot), "realme hotspot is eligible");
        check(VoWLANListenerPlan.isLocalInterface("swlan0", "172.28.250.17"), "Samsung AP remains eligible");
        check(VoWLANListenerPlan.isLocalInterface("ap0", "10.42.0.1"), "AP interface remains eligible");
        check(!VoWLANListenerPlan.isLocalInterface("rmnet_data0", wifi), "cellular interface rejected");
        check(!VoWLANListenerPlan.isLocalInterface("wlan0", "8.8.8.8"), "public ingress rejected");
        check(!VoWLANListenerPlan.isLocalInterface("lo", "127.0.0.1"), "loopback handled separately");
        check(!VoWLANListenerPlan.isLocalInterface(null, hotspot), "missing interface rejected");
        check(VoWLANNetworkPolicy.isOverlayInterface("tun0", "100.64.1.2"), "VPN policy unchanged");
        check(!VoWLANNetworkPolicy.permitsPeer("8.8.8.8", hotspot), "public peer rejected");
        check(VoWLANNetworkPolicy.permitsPeer("192.168.124.20", hotspot), "hotspot peer allowed");
        var routes = new DirectGatewayRoutes();
        var router = address("wlan0", wifi);
        var ap = address("wlan2", hotspot);
        var vpn = address("tun0", "100.64.0.9");
        var loop = new VoWLANGatewaySet.Address(ip("127.0.0.1"), VoWLANGatewaySet.Kind.LOOPBACK);
        var lan = new VoWLANGatewaySet.Address(ip("10.1.1.1"), VoWLANGatewaySet.Kind.LAN);
        var all = List.of(router, ap, vpn, loop, lan, ap);
        for (var local : all) routes.put(local.host(), 7592, 7593);
        routes.put(wifi, 45678, 45679);
        var live = VoWLANListenerPlan.liveRoutes(all, routes);
        check(live.size() == 2 && live.containsKey(wifi) && live.containsKey(hotspot), "only Wi-Fi and AP");
        var a = new VoWLANGatewaySet.Endpoint(hotspot, 7592, 7593);
        var b = new VoWLANGatewaySet.Endpoint(wifi, 45678, 45679);
        var c = new VoWLANGatewaySet.Endpoint(vpn.host(), 7592, 7593);
        var original = new VoWLANGatewaySet.Announcement(a, b, c);
        var switched = VoWLANListenerPlan.systemAnnouncement(original, live, java.util.Set.of(wifi));
        check(switched.primary().equals(b) && switched.lan().equals(a), "NSD follows client and actual ports");
        check(switched.overlay().equals(c), "overlay preserved as alternate");
        check(VoWLANListenerPlan.systemAnnouncement(original, live, java.util.Set.of()) == original,
                "no upstream classification");
        check(VoWLANListenerPlan.systemAnnouncement(original, live, java.util.Set.of(vpn.host())) == original,
                "overlay cannot displace private gateway");
        check(VoWLANListenerPlan.systemAnnouncement(switched, live, java.util.Set.of(wifi)) == switched,
                "no change while Wi-Fi remains primary");
        check(VoWLANListenerPlan.liveRoutes(List.of(ap, router), routes).equals(live), "enumeration order");
        check(VoWLANListenerPlan.liveRoutes(List.of(ap), routes).size() == 1, "withdraw stale address");
        routes.remove(wifi);
        var apOnly = VoWLANListenerPlan.liveRoutes(all, routes);
        var fallback = new VoWLANGatewaySet.Announcement(a, null, c);
        check(apOnly.size() == 1 && apOnly.containsKey(hotspot), "exclude failed Wi-Fi listener");
        check(VoWLANListenerPlan.systemAnnouncement(fallback, apOnly, java.util.Set.of(wifi)) == fallback,
                "never publish unbound Wi-Fi");
        routes.remove(hotspot);
        check(VoWLANListenerPlan.liveRoutes(all, routes).isEmpty(), "no private listener");
        System.out.println("VoWLANListenerPlanTests: " + checks + " checks passed");
    }

    private static java.net.Inet4Address ip(String host) throws Exception {
        return (java.net.Inet4Address) java.net.InetAddress.getByName(host);
    }

    private static VoWLANGatewaySet.Address address(String name, String host) throws Exception {
        return VoWLANGatewaySet.Address.local(name, ip(host));
    }

    private static void check(boolean condition, String message) {
        checks++;
        if (!condition) throw new AssertionError(message);
    }
}
