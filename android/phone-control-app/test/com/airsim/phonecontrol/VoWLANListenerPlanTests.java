package com.airsim.phonecontrol;

import java.util.List;

public final class VoWLANListenerPlanTests {
    private static int checks;
    public static void main(String[] args) {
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
        check(VoWLANListenerPlan.primary(hotspot, wifi, List.of(wifi, hotspot)).equals(hotspot),
                "connecting Wi-Fi preserves the existing hotspot listener");
        check(VoWLANListenerPlan.primary(wifi, hotspot, List.of(hotspot, wifi)).equals(wifi),
                "enumeration order changes do not replace an available primary");
        check(VoWLANListenerPlan.primary(wifi, hotspot, List.of(hotspot)).equals(hotspot),
                "disconnecting Wi-Fi promotes the remaining hotspot");
        check(VoWLANListenerPlan.primary(hotspot, wifi, List.of(wifi)).equals(wifi),
                "disappearing hotspot permits fallback");
        check(VoWLANListenerPlan.primary("", wifi, List.of(wifi, hotspot)).equals(wifi), "cold start");
        check(VoWLANListenerPlan.primary(wifi, wifi, List.of()) == null, "no stale primary without an interface");
        check(VoWLANListenerPlan.retainAdditional(hotspot, List.of("127.0.0.1"), hotspot),
                "promotion retains the same socket objects");
        check(!VoWLANListenerPlan.retainAdditional(wifi, List.of("127.0.0.1"), hotspot),
                "gone interface is retired");
        check(VoWLANListenerPlan.retainAdditional(wifi, List.of(wifi), hotspot), "valid secondary retained");
        check(!VoWLANNetworkPolicy.permitsPeer("8.8.8.8", hotspot), "public peer restriction unchanged");
        check(VoWLANNetworkPolicy.permitsPeer("192.168.124.20", hotspot), "hotspot private peer allowed");
        check(VoWLANListenerPlan.advertised(wifi, List.of(wifi, hotspot),
                List.of("wlan0", "wlan2"), List.of("wlan0")).equals(hotspot), "advertise realme AP instead of upstream");
        check(VoWLANListenerPlan.advertised(wifi, List.of(hotspot, wifi),
                List.of("wlan2", "wlan0"), List.of("wlan0")).equals(hotspot), "AP selection independent of order");
        check(VoWLANListenerPlan.advertised(wifi, List.of(wifi),
                List.of("wlan0"), List.of("wlan0")).equals(wifi), "Wi-Fi only retains current advertisement");
        check(VoWLANListenerPlan.advertised(wifi, List.of(wifi, hotspot),
                List.of("wlan0", "wlan2"), List.of()).equals(wifi), "unknown upstream classification falls back");
        check(VoWLANListenerPlan.advertised(wifi, List.of("8.8.8.8", wifi),
                List.of("wlan2", "wlan0"), List.of("wlan0")).equals(wifi), "public address never advertised");
        check(VoWLANListenerPlan.advertised(wifi, List.of("10.0.0.1", wifi),
                List.of("rmnet_data0", "wlan0"), List.of("wlan0")).equals(wifi), "cellular address never advertised");
        check(VoWLANListenerPlan.advertised(wifi, List.of("127.0.0.1", "100.64.1.2", wifi),
                List.of("lo", "tun0", "wlan0"), List.of("wlan0")).equals(wifi), "loopback and overlay are not AP candidates");
        check(VoWLANListenerPlan.advertised(wifi, List.of(hotspot, wifi),
                List.of("ap0", "wlan0"), List.of("wlan0")).equals(hotspot), "existing AP naming supported");
        System.out.println("VoWLANListenerPlanTests: " + checks + " checks passed");
    }
    private static void check(boolean condition, String message) {
        checks++;
        if (!condition) throw new AssertionError(message);
    }
}

