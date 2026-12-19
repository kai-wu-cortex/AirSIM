package com.airsim.phonecontrol;

import java.io.IOException;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

public final class VoWLANGatewaySetTests {
    private static final class Listener implements VoWLANGatewaySet.Gateway {
        final int control;
        int pcm;
        boolean call, closed;
        Listener(int control, int pcm) { this.control = control; this.pcm = pcm; }
        public int controlPort() { return control; }
        public int pcmPort() { return pcm; }
        public boolean ownsCall() { return call; }
        public void close() { closed = true; }
    }

    private static final class Harness {
        final DirectGatewayRoutes routes = new DirectGatewayRoutes();
        final VoWLANGatewaySet gateways = new VoWLANGatewaySet(routes);
        final Map<String, Listener> opened = new HashMap<>();
        final List<String> lost = new ArrayList<>(), failures = new ArrayList<>();
        String failHost;
        VoWLANGatewaySet.Announcement sync(VoWLANGatewaySet.Address... candidates) {
            return gateways.reconcile(List.of(candidates), ip -> {
                String host = ip.getHostAddress();
                if (host.equals(failHost)) throw new IOException("one interface unavailable");
                Listener pair = host.equals("192.168.31.64") ? new Listener(39777, 43567) : new Listener(7592, 7593);
                opened.put(host, pair);
                return pair;
            }, lost::add, (host, error) -> failures.add(host));
        }
    }

    private static Inet4Address ip(String host) throws Exception {
        return (Inet4Address) InetAddress.getByName(host);
    }

    public static void main(String[] args) throws Exception {
        VoWLANGatewaySet.Address wifi = VoWLANGatewaySet.Address.local("wlan0", ip("192.168.31.64"));
        VoWLANGatewaySet.Address ap = VoWLANGatewaySet.Address.local("ap0", ip("192.168.204.5"));
        VoWLANGatewaySet.Address vpn = VoWLANGatewaySet.Address.local("tun0", ip("100.64.10.2"));
        VoWLANGatewaySet.Address loop = new VoWLANGatewaySet.Address(ip("127.0.0.1"), VoWLANGatewaySet.Kind.LOOPBACK);
        check(VoWLANGatewaySet.Address.local("swlan0", ap.ip()).equals(ap), "Samsung hotspot");
        check(VoWLANGatewaySet.Address.local("wlan0", ip("8.8.8.8")) == null, "public Wi-Fi address");
        VoWLANNetworkPolicy.setCustomPrefixes(PrivateNetworkPolicy.parseAll("10.0.0.0/8, 30.0.0.0/8, 100.64.0.0/10"));
        check(VoWLANGatewaySet.Address.local("wlan0", ip("30.1.2.3")) != null, "custom Wi-Fi network");
        for (String name : List.of("rmnet0", "ccmni0", "avf_tap_fixed", "lo")) {
            check(VoWLANGatewaySet.Address.local(name, ip("10.20.1.2")) == null, "not a LAN interface " + name);
            check(VoWLANGatewaySet.Address.local(name, vpn.ip()) == null, "not a VPN " + name);
        }
        for (String host : List.of("127.0.0.1", "0.0.0.0", "224.0.0.1")) {
            check(VoWLANGatewaySet.Address.local("wlan0", ip(host)) == null, "not a LAN address " + host);
        }
        var custom = VoWLANGatewaySet.Address.local("eth0", ip("10.1.1.1"));
        var withCustom = new Harness().sync(custom, ap, wifi);
        check(withCustom.primary().host().equals(ap.host()) && withCustom.lan().host().equals(wifi.host()),
                "custom LAN must not displace Wi-Fi");
        var twoWlan = new Harness().sync(wifi, VoWLANGatewaySet.Address.local("wlan1", ap.ip()));
        check(twoWlan.lan() != null && !twoWlan.primary().host().equals(twoWlan.lan().host()),
                "vendor AP named wlan1 is also discoverable");
        VoWLANNetworkPolicy.setCustomPrefixes(List.of());

        Harness h = new Harness();
        var before = h.sync(wifi, loop);
        check(before.primary().host().equals(wifi.host()) && before.lan() == null, "one Wi-Fi address");
        Listener live = h.opened.get(wifi.host());
        live.call = true;
        var both = h.sync(loop, wifi, ap, vpn, wifi);
        check(h.gateways.hasCall() && h.opened.get(wifi.host()) == live && !live.closed,
                "joining hotspot cannot replace an ongoing Wi-Fi call");
        check(both.equals(h.sync(vpn, ap, wifi, loop)), "stable across enumeration changes");
        Map<String, String> txt = new HashMap<>();
        both.writeTo(txt::put);
        check(txt.equals(Map.of("host", ap.host(), "control_port", "7592", "pcm_port", "7593",
                "lan_host", wifi.host(), "lan_control_port", "39777", "lan_pcm_port", "43567",
                "alt_host", vpn.host(), "alt_control_port", "7592", "alt_pcm_port", "7593")),
                "Bonjour must use actual ports, including independent dynamic fallback");
        check(h.routes.forHost(wifi.host()).equals(new DirectGatewayRoutes.Ports(39777, 43567))
                && h.routes.forHost(ap.host()).equals(new DirectGatewayRoutes.Ports(7592, 7593))
                && h.routes.forHost(loop.host()) != null && h.routes.forHost(vpn.host()) != null,
                "manual pairing must find the listeners on its exact receiving interface");

        Listener hotspot = h.opened.get(ap.host());
        check(before.equals(h.sync(loop, wifi)) && hotspot.closed && !live.closed, "hotspot removed");
        check(h.lost.contains(ap.host()) && !h.lost.contains(wifi.host()) && h.routes.forHost(ap.host()) == null,
                "only the lost interface retires its lease");
        h.failHost = ap.host();
        check(before.equals(h.sync(wifi, ap, loop)) && h.failures.contains(ap.host()) && !live.closed,
                "failed hotspot bind leaves working Wi-Fi as primary");
        h.failHost = null;
        check(both.equals(h.sync(ap, wifi, loop, vpn)), "retry failed interface");
        live.pcm = -1;
        var draining = h.sync(wifi, ap, loop, vpn);
        check(draining.lan() == null && !live.closed && h.gateways.hasCall()
                && h.routes.forHost(wifi.host()) == null, "protect established audio while listener is unhealthy");
        live.call = false;
        hotspot = h.opened.get(ap.host());
        hotspot.call = true;
        h.failHost = wifi.host();
        var degraded = h.sync(ap, wifi, loop, vpn);
        check(degraded.primary().host().equals(ap.host()) && degraded.lan() == null
                && degraded.overlay().host().equals(vpn.host()) && !hotspot.closed,
                "failed Wi-Fi listener cannot disrupt hotspot or Tailscale");
        check(live.closed && h.routes.forHost(wifi.host()) == null, "withdraw stale manual ports");
        h.failHost = null;
        check(both.equals(h.sync(wifi, ap, loop, vpn)), "recover per-IP listener");
        var dhcp = VoWLANGatewaySet.Address.local("wlan0", ip("192.168.31.65"));
        var changed = h.sync(dhcp, ap, vpn, loop);
        check(changed.lan().host().equals(dhcp.host()) && h.routes.forHost(wifi.host()) == null
                && !hotspot.closed, "DHCP change preserves hotspot lease");
        txt.clear();
        h.sync(loop, vpn).writeTo(txt::put);
        check(txt.isEmpty() && h.routes.forHost(loop.host()) != null, "manual-only listeners stay private");
        h.gateways.stop();
        check(!h.gateways.hasListeners() && h.routes.forHost(loop.host()) == null
                && h.routes.forHost(vpn.host()) == null, "service shutdown");
        System.out.println("VoWLANGatewaySetTests passed");
    }

    private static void check(boolean condition, String message) {
        if (!condition) throw new AssertionError(message);
    }
}
