package com.airsim.phonecontrol;

import java.io.IOException;
import java.net.InetAddress;
import java.util.HashMap;
import java.util.Map;
import java.util.function.BooleanSupplier;
import javax.jmdns.JmDNS;
import javax.jmdns.ServiceInfo;

/** Interface-bound discovery for every live private WLAN/AP gateway.
 * Only public discovery metadata is sent; gateways still authenticate every request.
 */
final class HotspotDiscoveryPublisher implements AutoCloseable {
    private record Publisher(JmDNS dns, DirectGatewayRoutes.Ports ports) {}
    private final Map<String, Publisher> publishers = new HashMap<>();
    private record Retry(DirectGatewayRoutes.Ports ports, long at) {}
    private final Map<String, Retry> retries = new HashMap<>();
    private long generation;

    void sync(Map<String, DirectGatewayRoutes.Ports> routes, String agentID,
              String deviceName, String manufacturer, String model, String kind) {
        sync(routes, agentID, deviceName, manufacturer, model, kind, 0L, () -> true);
    }

    synchronized void sync(Map<String, DirectGatewayRoutes.Ports> routes, String agentID,
                           String deviceName, String manufacturer, String model, String kind,
                           long networkGeneration, BooleanSupplier current) {
        if (!current.getAsBoolean()) return;
        // A reconnection may reuse the same IP and ports with a different multicast socket.
        if (generation != networkGeneration) {
            close();
            generation = networkGeneration;
        }
        for (String host : new java.util.ArrayList<>(publishers.keySet())) {
            Publisher old = publishers.get(host);
            if (!old.ports().equals(routes.get(host))) {
                closeOne(old.dns());
                publishers.remove(host);
                BridgeLog.info("vowlan_interface_discovery_stopped reason=route_changed");
            }
        }
        retries.keySet().retainAll(routes.keySet());
        for (Map.Entry<String, DirectGatewayRoutes.Ports> route : routes.entrySet()) {
            if (!current.getAsBoolean()) return;
            String host = route.getKey();
            DirectGatewayRoutes.Ports ports = route.getValue();
            if (publishers.containsKey(host)) continue;
            Retry retry = retries.get(host);
            if (retry != null && ports.equals(retry.ports())
                    && android.os.SystemClock.elapsedRealtime() < retry.at()) continue;
            String label = VoWLANListenerPlan.interfaceForHost(host);
            JmDNS pending = null;
            try {
                pending = JmDNS.create(InetAddress.getByName(host),
                        "airsim-local-" + agentID.substring(Math.max(0, agentID.length() - 8)) + "-" + host.replace('.', '-'));
                if (!current.getAsBoolean()) return;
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
                if (!current.getAsBoolean()) return;
                publishers.put(host, new Publisher(pending, ports));
                pending = null;
                retries.remove(host);
                BridgeLog.info("vowlan_interface_discovery_started provider=jmdns interface=" + label);
            } catch (IOException | RuntimeException error) {
                if (!current.getAsBoolean()) return;
                retries.put(host, new Retry(ports, android.os.SystemClock.elapsedRealtime() + 30_000));
                BridgeLog.info("vowlan_interface_discovery_failed provider=jmdns interface=" + label
                        + " reason=" + error.getClass().getSimpleName() + " retry_ms=30000");
            } finally {
                closeOne(pending);
            }
        }
    }

    @Override public synchronized void close() {
        for (Publisher publisher : publishers.values()) closeOne(publisher.dns());
        publishers.clear();
        retries.clear();
    }

    private static void closeOne(JmDNS dns) {
        if (dns != null) try { dns.close(); } catch (IOException | RuntimeException ignored) {}
    }
}
