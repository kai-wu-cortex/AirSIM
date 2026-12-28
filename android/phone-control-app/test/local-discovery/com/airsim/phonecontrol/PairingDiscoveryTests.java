package com.airsim.phonecontrol;

import android.content.Context;
import android.os.SystemClock;
import java.util.Map;
import java.util.Set;
import javax.jmdns.JmDNS;

public final class PairingDiscoveryTests {
    private static final String WIFI = "192.168.1.17", AP = "192.168.43.9";
    private static final Map<String, String> HOSTS = Map.of(WIFI, "wlan0", AP, "ap0");
    private static int checks;

    public static void main(String[] args) throws Exception {
        var session = PairingSession.create(System.currentTimeMillis());
        pairingOnBothInterfaces(session);
        pairingRetry(session);
        cancellationAndExpiry(session);
        gatewayGenerationAndBackoff();
        String logs = String.join("\n", BridgeLog.messages);
        check(logs.contains("interface=wlan0") && logs.contains("interface=ap0"), "logs contain interface labels");
        check(logs.contains("reason=IOException"), "logs explain registration failure");
        check(!logs.contains(WIFI) && !logs.contains(AP) && !logs.contains("private-agent-id")
                && !logs.contains(session.id()) && !logs.contains(PairingCrypto.base64URL(session.publicKey()))
                && !logs.contains(session.code()) && !logs.contains("private-id"), "redacted diagnostics");
        System.out.println("PairingDiscoveryTests: " + checks + " checks passed");
    }

    private static void pairingOnBothInterfaces(PairingSession session) {
        var context = new Context();
        try (var publisher = new PairingDiscoveryPublisher()) {
            publisher.syncInterfaces(context, 7654, session, true, HOSTS);
            check(JmDNS.created.size() == 2, "one publisher per interface");
            for (var dns : JmDNS.created) {
                var txt = dns.service.txt;
                check(txt.keySet().equals(Set.of("v", "pcid", "session", "key", "expires", "e2e")),
                        "only public pairing attributes");
                check(txt.equals(PairingDiscoveryPublisher.attributes(session, true)), "same NSD and mDNS capabilities");
                check("1".equals(txt.get("pcid")) && "1".equals(txt.get("e2e")), "modern pairing supported");
            }
            check(!PairingDiscoveryPublisher.attributes(session, false).containsKey("e2e"), "AVF omits E2E");
            publisher.syncInterfaces(context, 7654, session, true, HOSTS);
            check(JmDNS.created.size() == 2 && context.wifi.creates == 1, "repeat scan is idempotent");
            publisher.syncInterfaces(context, 7654, session, true, Map.of(AP, "ap0"));
            for (var dns : JmDNS.created) check(dns.closed == WIFI.equals(dns.host), "retain healthy AP");
            publisher.syncInterfaces(context, 7654, session, true, Map.of(AP, "wlan2"));
            check(JmDNS.created.size() == 3 && !JmDNS.created.get(2).closed, "same IP on a new interface");
            publisher.syncInterfaces(context, 7654, session, true, Map.of(AP, "wlan2", "192.168.43.10", "wlan2",
                    WIFI, "wlan_private-id", "192.168.1.18", "wlan_private-id-2"));
            var active = JmDNS.created.stream().filter(d -> !d.closed).toList();
            check(active.size() == 4, "one service per address even for identical labels");
            check(active.stream().map(d -> d.name).distinct().count() == 4, "unique host names");
            check(active.stream().map(d -> d.service.name).distinct().count() == 4, "unique service names");
            publisher.syncInterfaces(context, 7654, session, true, Map.of());
            check(!context.wifi.last.held && JmDNS.created.stream().allMatch(d -> d.closed), "no leaked resources");
        }
    }

    private static void pairingRetry(PairingSession session) {
        JmDNS.created.clear();
        SystemClock.now = 0;
        var context = new Context();
        try (var publisher = new PairingDiscoveryPublisher()) {
            JmDNS.failingHost = WIFI;
            context.wifi.deny = true;
            publisher.syncInterfaces(context, 7654, session, false, HOSTS);
            check(JmDNS.created.size() == 2, "one failure doesn't block other interfaces");
            for (var dns : JmDNS.created) check(dns.closed == WIFI.equals(dns.host), "failed publisher closed");
            JmDNS.failingHost = "";
            context.wifi.deny = false;
            SystemClock.now = 14_999;
            publisher.syncInterfaces(context, 7654, session, false, HOSTS);
            check(JmDNS.created.size() == 2, "backoff before retry");
            SystemClock.now++;
            publisher.syncInterfaces(context, 7654, session, false, HOSTS);
            check(JmDNS.created.size() == 3 && JmDNS.created.get(2).service != null, "retry only failed route");
            SystemClock.now = 30_000;
            publisher.syncInterfaces(context, 7654, session, false, HOSTS);
            check(context.wifi.last.held && JmDNS.created.size() == 3, "multicast permission recovery");
        }
        check(!context.wifi.last.held && JmDNS.created.stream().allMatch(d -> d.closed), "close after retry");
    }

    private static void cancellationAndExpiry(PairingSession session) throws Exception {
        JmDNS.created.clear();
        var context = new Context();
        try (var publisher = new PairingDiscoveryPublisher()) {
            JmDNS.onRegistration = publisher::cancel;
            publisher.syncInterfaces(context, 7654, session, true, HOSTS);
            publisher.syncInterfaces(context, 7654, session, true, HOSTS);
            check(JmDNS.created.size() == 1 && JmDNS.created.get(0).closed, "cancel during registration");
            check(!context.wifi.last.held, "cancelled pairing releases lock");
        } finally { JmDNS.onRegistration = null; }
        try (var publisher = new PairingDiscoveryPublisher()) {
            publisher.syncInterfaces(context, 7654, PairingSession.create(0), true, HOSTS);
            check(JmDNS.created.size() == 1 && !context.wifi.last.held, "expired session never advertises");
        }
    }

    private static void gatewayGenerationAndBackoff() {
        JmDNS.created.clear();
        var routes = Map.of(WIFI, new DirectGatewayRoutes.Ports(7600, 7601));
        try (var publisher = new HotspotDiscoveryPublisher()) {
            var current = new java.util.concurrent.atomic.AtomicBoolean(true);
            JmDNS.onRegistration = () -> current.set(false);
            publisher.sync(routes, "private-agent-id", "test", "test", "test", "avf", 1, current::get);
            check(JmDNS.created.get(0).closed, "stale in-flight gateway registration discarded");
            JmDNS.onRegistration = null;
            publisher.sync(routes, "private-agent-id", "test", "test", "test", "avf", 2, () -> true);
            publisher.sync(routes, "private-agent-id", "test", "test", "test", "avf", 2, () -> true);
            check(JmDNS.created.size() == 2, "same network reused");
            JmDNS.failingHost = WIFI;
            publisher.sync(routes, "private-agent-id", "test", "test", "test", "avf", 3, () -> true);
            check(JmDNS.created.size() == 3 && JmDNS.created.stream().allMatch(d -> d.closed),
                    "new network with reused IP replaces publisher, failed attempt closes");
            JmDNS.failingHost = "";
            var rebound = Map.of(WIFI, new DirectGatewayRoutes.Ports(7700, 7701));
            publisher.sync(rebound, "private-agent-id", "test", "test", "test", "avf", 3, () -> true);
            check(JmDNS.created.size() == 4 && !JmDNS.created.get(3).closed, "new ports skip stale backoff");
        } finally {
            JmDNS.onRegistration = null;
            JmDNS.failingHost = "";
        }
    }

    private static void check(boolean valid, String message) {
        checks++;
        if (!valid) throw new AssertionError(message);
    }
}
