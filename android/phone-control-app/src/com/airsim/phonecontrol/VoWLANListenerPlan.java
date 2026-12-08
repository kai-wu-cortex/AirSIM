package com.airsim.phonecontrol;

import java.util.List;

/** Keeps an available listener stable while serving other private Wi-Fi/AP interfaces. */
final class VoWLANListenerPlan {
    private VoWLANListenerPlan() {}

    static boolean isLocalInterface(String name, String host) {
        return name != null
                && (name.startsWith("wlan") || name.startsWith("swlan") || name.startsWith("ap"))
                && VoWLANNetworkPolicy.isVoWLANInterface(name, host);
    }

    static String primary(String current, String preferred, List<String> available) {
        if (current != null && available.contains(current)) return current;
        if (preferred != null && available.contains(preferred)) return preferred;
        return available.isEmpty() ? null : available.get(0);
    }

    static boolean retainAdditional(String host, List<String> wanted, String nextPrimary) {
        return wanted.contains(host) || host.equals(nextPrimary);
    }

    // Hotspot-client test configuration: prefer a live local interface distinct
    // from the Wi-Fi client interfaces identified by ConnectivityManager.
    static String advertised(String current, List<String> hosts, List<String> names,
                             List<String> wifiClients) {
        if (wifiClients.isEmpty()) return current; // No reliable upstream classification.
        for (int i = 0; i < hosts.size(); i++) {
            if (isLocalInterface(names.get(i), hosts.get(i)) && !wifiClients.contains(names.get(i)))
                return hosts.get(i);
        }
        return current;
    }
    // System NSD normally publishes on the upstream Wi-Fi. APs get their own
    // interface-bound record, each with its corresponding reachable host.
    static String systemAdvertised(String current, List<String> hosts, List<String> names,
                                   List<String> wifiClients) {
        for (int i = 0; i < hosts.size(); i++) {
            if (isLocalInterface(names.get(i), hosts.get(i)) && wifiClients.contains(names.get(i)))
                return hosts.get(i);
        }
        return current;
    }
}
