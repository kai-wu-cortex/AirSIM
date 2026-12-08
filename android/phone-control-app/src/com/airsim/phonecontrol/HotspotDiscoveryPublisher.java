package com.airsim.phonecontrol;

import java.io.IOException;
import java.net.InetAddress;
import java.util.HashMap;
import java.util.Map;
import javax.jmdns.JmDNS;
import javax.jmdns.ServiceInfo;

/** Interface-bound discovery for every live private WLAN/AP gateway.
 * Only public discovery metadata is sent; gateways still authenticate every request.
 */
final class HotspotDiscoveryPublisher implements AutoCloseable {
    private record Publisher(JmDNS dns, DirectGatewayRoutes.Ports ports) {}
    private final Map<String, Publisher> publishers = new HashMap<>();
    private final Map<String, Long> retries = new HashMap<>();

    synchronized void sync(Map<String, DirectGatewayRoutes.Ports> routes, String agentID,
                           String deviceName, String manufacturer, String model, String kind) {
        for (String host : new java.util.ArrayList<>(publishers.keySet())) {
            Publisher old = publishers.get(host);
            if (!old.ports().equals(routes.get(host))) {
                closeOne(old.dns());
                publishers.remove(host);
            }
        }
        retries.keySet().retainAll(routes.keySet());
        for (Map.Entry<String, DirectGatewayRoutes.Ports> route : routes.entrySet()) {
            String host = route.getKey();
            DirectGatewayRoutes.Ports ports = route.getValue();
            if (publishers.containsKey(host)) continue;
            long now = android.os.SystemClock.elapsedRealtime();
            if (now < retries.getOrDefault(host, 0L)) continue;
            retries.put(host, now + 30_000);
            JmDNS pending = null;
            try {
                pending = JmDNS.create(InetAddress.getByName(host),
                        "airsim-local-" + agentID.substring(Math.max(0, agentID.length() - 8)) + "-" + host.replace('.', '-'));
                Map<String, String> txt = new HashMap<>();
                txt.put("v", "1");
                txt.put("agent_id", agentID);
                txt.put("agent_kind", kind);
                txt.put("device_name", deviceName);
                txt.put("manufacturer", manufacturer);
                txt.put("model", model);
                txt.put("host", host);
                txt.put("control_port", Integer.toString(ports.controlPort()));
                txt.put("pcm_port", Integer.toString(ports.pcmPort()));
                txt.put("caps", "control,pcm");
                pending.registerService(ServiceInfo.create("_airsim-vowlan._tcp.local.",
                        "AirSIM-local-" + agentID.substring(Math.max(0, agentID.length() - 8)) + "-" + host.replace('.', '-'),
                        ports.controlPort(), 0, 0, txt));
                publishers.put(host, new Publisher(pending, ports));
                retries.remove(host);
                BridgeLog.info("vowlan_hotspot_discovery_started host=" + host);
            } catch (IOException | RuntimeException error) {
                if (pending != null) try { pending.close(); } catch (IOException ignored) {}
                BridgeLog.error("vowlan_hotspot_discovery_failed", error);
            }
        }
    }

    @Override public synchronized void close() {
        for (Publisher publisher : publishers.values()) closeOne(publisher.dns());
        publishers.clear();
        retries.clear();
    }

    private static void closeOne(JmDNS dns) {
        if (dns != null) try { dns.close(); } catch (IOException ignored) {}
    }
}
