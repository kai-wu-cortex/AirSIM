package com.airsim.phonecontrol;

import java.io.IOException;
import java.net.InetAddress;
import java.util.HashMap;
import java.util.Map;
import javax.jmdns.JmDNS;
import javax.jmdns.ServiceInfo;

/** Interface-bound discovery for tethering interfaces absent from Android Networks.
 * Only public discovery metadata is sent; gateways still authenticate every request.
 */
final class HotspotDiscoveryPublisher implements AutoCloseable {
    private JmDNS dns;
    private String binding = "";
    private long retryAfter;

    synchronized void sync(String host, DirectGatewayRoutes.Ports ports, String agentID,
                           String deviceName, String manufacturer, String model, String kind) {
        String next = host + ":" + ports.controlPort() + ":" + ports.pcmPort();
        if (dns != null && binding.equals(next)) return;
        long now = android.os.SystemClock.elapsedRealtime();
        if (now < retryAfter) return;
        close();
        retryAfter = now + 30_000;
        JmDNS pending = null;
        try {
            pending = JmDNS.create(InetAddress.getByName(host),
                    "airsim-hotspot-" + agentID.substring(Math.max(0, agentID.length() - 8)));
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
                    "AirSIM-hotspot-" + agentID.substring(Math.max(0, agentID.length() - 8)),
                    ports.controlPort(), 0, 0, txt));
            dns = pending;
            binding = next;
            retryAfter = 0;
            BridgeLog.info("vowlan_hotspot_discovery_started host=" + host);
        } catch (IOException | RuntimeException error) {
            if (pending != null) try { pending.close(); } catch (IOException ignored) {}
            BridgeLog.error("vowlan_hotspot_discovery_failed", error);
        }
    }

    @Override public synchronized void close() {
        JmDNS old = dns;
        dns = null;
        binding = "";
        if (old != null) try { old.close(); } catch (IOException ignored) {}
    }
}

