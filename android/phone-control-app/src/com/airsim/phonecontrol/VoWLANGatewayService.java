package com.airsim.phonecontrol;

import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.app.role.RoleManager;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkRequest;
import android.net.NetworkCapabilities;
import android.net.LinkProperties;
import android.os.IBinder;

import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.NetworkInterface;
import java.net.Socket;
import java.util.Enumeration;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class VoWLANGatewayService extends Service {
    // DJOneHub owns 7590/7591 on devices where both apps are installed.
    // AirSIM advertises these independent ports through Bonjour.
    public static final int CONTROL_PORT = 7592;
    public static final int PCM_PORT = 7593;
    private static final String ACTION_RELOAD_SETTINGS = "com.airsim.phonecontrol.action.RELOAD_NETWORK_SETTINGS";
    private static final com.airsim.phonecontrol.ServiceStartGate START_GATE =
            new com.airsim.phonecontrol.ServiceStartGate();
    private static volatile VoWLANGatewayService instance;
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final NotificationUpdateGate notificationGate = new NotificationUpdateGate();
    private volatile boolean running;
    private final VoWLANNetworkRecoveryGate networkRecovery = new VoWLANNetworkRecoveryGate();
    private final Map<Network, String> wifiNetworks = new HashMap<>();
    private final Object networkSignal = new Object();
    private boolean networkWakeRequested;
    private ConnectivityManager connectivity;
    private ConnectivityManager.NetworkCallback networkCallback;
    private VoWLANControlGateway control;
    private VoWLANPCMRelay pcm;
    private record ExtraGateway(VoWLANControlGateway control, VoWLANPCMRelay pcm) {}
    private final Map<String, ExtraGateway> extraGateways = new HashMap<>();
    static final DirectGatewayRoutes DIRECT_ROUTES = new DirectGatewayRoutes();
    private volatile NsdManager.RegistrationListener advertisement;
    private final HotspotDiscoveryPublisher hotspotDiscovery = new HotspotDiscoveryPublisher();
    private final DiscoveryMulticastLease discoveryMulticast = new DiscoveryMulticastLease();
    private final VoWLANAdvertisementEpoch advertisementEpoch = new VoWLANAdvertisementEpoch();
    private volatile long advertisementRetryAt;
    private String activeHotspot = "";
    private String lastDiagnosticState = "";
    private static volatile String currentDiagnosticState = "尚未检查";

    static String currentDiagnosticState() {
        return currentDiagnosticState;
    }

    public static void start(Context context) {
        try {
            START_GATE.request(() -> context.startForegroundService(
                    new Intent(context, VoWLANGatewayService.class)) != null);
        } catch (RuntimeException error) { BridgeLog.error("vowlan_service_start_failed", error); }
    }

    @Override public void onCreate() {
        super.onCreate();
        currentDiagnosticState = "服务正在启动";
        BridgeLog.info("vowlan_service_created");
        startForeground(BridgeNotification.VOWLAN_ID, BridgeNotification.vowlan(this, "正在发现 VoWLAN 网络"),
                ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING);
        running = true;
        instance = this;
        START_GATE.created(this);
        observeWiFiNetworks();
        worker.execute(this::lifecycleLoop);
    }

    /**
     * Re-reads user port settings. Gateways are re-established by the lifecycle
     * loop; a live call is never torn down mid-conversation.
     */
    public static void restartAfterSettingsChange(Context context) {
        try {
            Intent intent = new Intent(context, VoWLANGatewayService.class)
                    .setAction(ACTION_RELOAD_SETTINGS);
            context.startForegroundService(intent);
        } catch (RuntimeException error) {
            BridgeLog.error("vowlan_settings_reload_failed", error);
        }
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent != null && ACTION_RELOAD_SETTINGS.equals(intent.getAction())) {
            NetworkSettings.apply(this);
            if ((control != null && control.ownsCall()) || (pcm != null && pcm.hasActiveSession())) {
                BridgeLog.info("vowlan_settings_deferred_midcall");
            } else {
                BridgeLog.info("vowlan_settings_reloading control_port=" + NetworkSettings.controlPort(this)
                        + " pcm_port=" + NetworkSettings.pcmPort(this));
                synchronized (networkSignal) {
                    networkWakeRequested = true;
                    networkSignal.notifyAll();
                }
            }
        }
        return START_STICKY;
    }
    @Override public IBinder onBind(Intent intent) { return null; }

    private void lifecycleLoop() {
        while (running) {
            try {
                if (networkRecovery.consume(android.os.SystemClock.elapsedRealtime())) {
                    // Re-register discovery only. Never tear down a working control/PCM socket.
                    invalidateAdvertisementForNetworkChange();
                    BridgeLog.watchdog("vowlan_network_recovery action=republish_discovery sockets=preserved");
                }
                Inet4Address hotspot = findAddress(true);
                List<Inet4Address> extraAddresses = additionalAddresses();
                List<String> localHosts = new ArrayList<>();
                for (Inet4Address address : extraAddresses) {
                    if (!address.isLoopbackAddress()
                            && !VoWLANNetworkPolicy.isOverlayIPv4(address.getHostAddress())) {
                        localHosts.add(address.getHostAddress());
                    }
                }
                String primaryHost = VoWLANListenerPlan.primary(activeHotspot,
                        hotspot == null ? null : hotspot.getHostAddress(), localHosts);
                hotspot = primaryHost == null ? null : (Inet4Address) InetAddress.getByName(primaryHost);
                extraAddresses.removeIf(address -> address.getHostAddress().equals(primaryHost));
                Inet4Address avf = RuntimeMode.isStandalone(this)
                        ? (Inet4Address) InetAddress.getByName("127.0.0.1") : findAddress(false);
                if (!activeHotspot.isEmpty() && (hotspot == null || !hotspot.getHostAddress().equals(activeHotspot))
                        && ((control != null && control.ownsCall()) || (pcm != null && pcm.hasActiveSession()))) {
                    BridgeLog.info("hotspot_lost_no_midcall_handover action=end_current_call");
                    DirectCallOwnership.disconnectHost(activeHotspot);
                }
                boolean paired = VoWLANPairingStore.configured(this);
                RoleManager roleManager = getSystemService(RoleManager.class);
                boolean dialerRoleHeld = roleManager != null
                        && roleManager.isRoleAvailable(RoleManager.ROLE_DIALER)
                        && roleManager.isRoleHeld(RoleManager.ROLE_DIALER);
                boolean agentReady = false;
                boolean pcmReady = false;
                if (avf != null && paired && AppConfig.configured(this)) {
                    boolean sameRunningGateway = (control != null && control.localPort() > 0
                            && pcm != null && pcm.localPort() > 0) || !extraGateways.isEmpty();
                    if (sameRunningGateway) {
                        // 不用空 TCP 探针打扰正在使用的单会话 PCM bridge。已启动的 relay
                        // 会在真实客户端连接时完成内部握手并报告精确错误。
                        agentReady = true;
                        pcmReady = VoWLANNetworkPolicy.pcmBackendReady(RuntimeMode.isStandalone(this),
                                RuntimeMode.isStandalone(this) && ShizukuBridgeManager.get(this).bridgeRunning(), true, false);
                    } else {
                        try {
                            String status = new AgentClient(this).status();
                            agentReady = status.contains("\"configured\":true") || status.contains("\"ok\":true");
                        } catch (Exception error) {
                            BridgeLog.error("vowlan_agent_probe_failed", error);
                        }
                        boolean standalone = RuntimeMode.isStandalone(this);
                        pcmReady = VoWLANNetworkPolicy.pcmBackendReady(standalone,
                                standalone && ShizukuBridgeManager.get(this).bridgeRunning(), false,
                                !standalone && portOpen(avf, 7580));
                    }
                }
                diagnosticState(hotspot, avf, paired, agentReady, pcmReady, dialerRoleHeld);
                if (VoWLANNetworkPolicy.shouldAdvertise(
                        hotspot != null || !extraAddresses.isEmpty(), paired, agentReady, pcmReady, dialerRoleHeld)) {
                    // A Wi-Fi gateway and a userspace-VPN loopback gateway coexist.
                    // Never close the active VPN call because Wi-Fi disappeared.
                    // Start overlay/loopback listeners first so the Bonjour record can
                    // include the Tailscale endpoint in the same advertisement.
                    if (syncAdditionalGateways(extraAddresses, avf, primaryHost)) {
                        invalidateAdvertisementForNetworkChange();
                    }
                    if (hotspot != null) ensureStarted(hotspot, avf);
                    else stopPrimaryGateway();
                    Map<String, DirectGatewayRoutes.Ports> discoveryRoutes = localDiscoveryRoutes();
                    if (discoveryRoutes.isEmpty()) discoveryMulticast.close();
                    else discoveryMulticast.acquire(this);
                    hotspotDiscovery.sync(discoveryRoutes, AndroidAgentIdentity.agentID(this),
                            AndroidAgentIdentity.deviceName(), android.os.Build.MANUFACTURER,
                            android.os.Build.MODEL, RuntimeMode.isStandalone(this) ? "standalone" : "avf");
                    update(hotspot != null ? "VoWLAN 就绪 · " + hotspot.getHostAddress()
                            : "手动直连网关就绪 · 可通过 Tailscale 连接");
                } else if (paired && agentReady && dialerRoleHeld && hasVoWLANCall()) {
                    update("通话控制保持连接 · PCM 音频桥待恢复");
                } else {
                    stopGateways();
                    update(!dialerRoleHeld ? "请将 AirSIM 设为默认电话应用"
                            : !paired ? "VoWLAN 未配对"
                            : hotspot == null ? "正在等待同网 Wi-Fi 或三星热点"
                            : !agentReady ? RuntimeMode.agentLabel(this) + " 尚未就绪" : "PCM 音频桥尚未就绪");
                }
                waitForNetworkCycle(networkRecovery.nextDelay(android.os.SystemClock.elapsedRealtime(), 5_000));
            } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
                return;
            } catch (Exception error) {
                currentDiagnosticState = "服务异常：" + error.getClass().getSimpleName();
                BridgeLog.error("vowlan_lifecycle_failed", error);
                stopGateways();
                update("VoWLAN 正在恢复");
                try { Thread.sleep(2_000); }
                catch (InterruptedException interrupted) { Thread.currentThread().interrupt(); return; }
            }
        }
    }

    private void observeWiFiNetworks() {
        connectivity = getSystemService(ConnectivityManager.class);
        if (connectivity == null) return;
        ConnectivityManager.NetworkCallback callback = new ConnectivityManager.NetworkCallback() {
            @Override public void onAvailable(Network network) { changed(network, "available", false); }
            @Override public void onLost(Network network) { changed(network, "", true); }
            @Override public void onLinkPropertiesChanged(Network network, LinkProperties properties) {
                List<String> addresses = new ArrayList<>();
                for (android.net.LinkAddress address : properties.getLinkAddresses()) {
                    if (address.getAddress() instanceof Inet4Address) addresses.add(address.getAddress().getHostAddress());
                }
                java.util.Collections.sort(addresses);
                changed(network, properties.getInterfaceName() + ":" + addresses, false);
            }
            private void changed(Network network, String link, boolean lost) {
                synchronized (wifiNetworks) {
                    if (!running) return;
                    if (lost) wifiNetworks.remove(network);
                    else if (!"available".equals(link) || !wifiNetworks.containsKey(network)) wifiNetworks.put(network, link);
                    List<String> signatures = new ArrayList<>();
                    for (Map.Entry<Network, String> item : wifiNetworks.entrySet()) {
                        signatures.add(item.getKey().getNetworkHandle() + ":" + item.getValue());
                    }
                    java.util.Collections.sort(signatures);
                    networkRecovery.observe(signatures.toString(), android.os.SystemClock.elapsedRealtime());
                }
                synchronized (networkSignal) { networkWakeRequested = true; networkSignal.notifyAll(); }
            }
        };
        try {
            // A local-only Wi-Fi network must count even before internet validation succeeds.
            connectivity.registerNetworkCallback(new NetworkRequest.Builder()
                    .addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(), callback);
            networkCallback = callback;
        } catch (RuntimeException error) {
            BridgeLog.error("vowlan_network_observer_failed_polling_retained", error);
        }
    }

    private synchronized void invalidateAdvertisementForNetworkChange() {
        NsdManager.RegistrationListener previous = advertisement;
        // Retire identity before unregistering: an old registration success can arrive late.
        advertisement = null;
        advertisementEpoch.invalidate();
        advertisementRetryAt = 0;
        NsdManager manager = getSystemService(NsdManager.class);
        if (previous != null && manager != null) {
            try { manager.unregisterService(previous); } catch (RuntimeException ignored) {}
        }
    }

    private void waitForNetworkCycle(long delayMillis) throws InterruptedException {
        synchronized (networkSignal) {
            if (!networkWakeRequested && running) networkSignal.wait(delayMillis);
            networkWakeRequested = false;
        }
    }

    private synchronized void ensureStarted(Inet4Address hotspot, Inet4Address avf) throws Exception {
        if (!running) return;
        String host = hotspot.getHostAddress();
        if (host.equals(activeHotspot) && control != null && control.localPort() > 0
                && pcm != null && pcm.localPort() > 0) { retryAdvertisement(); return; }
        ExtraGateway promoted = extraGateways.remove(host);
        stopPrimaryGateway();
        if (promoted != null) {
            control = promoted.control();
            pcm = promoted.pcm();
            activeHotspot = host;
            retryAdvertisement();
            BridgeLog.info("vowlan_primary_promoted sockets=preserved host=" + host);
            return;
        }
        VoWLANControlGateway nextControl = new VoWLANControlGateway(this);
        VoWLANPCMRelay nextPCM = new VoWLANPCMRelay(this);
        nextControl.start(hotspot, NetworkSettings.controlPort(this));
        try {
            nextPCM.start(hotspot, NetworkSettings.pcmPort(this), new InetSocketAddress(avf, 7580));
        } catch (Exception error) {
            nextControl.close();
            throw error;
        }
        control = nextControl;
        pcm = nextPCM;
        activeHotspot = host;
        DIRECT_ROUTES.put(host, control.localPort(), pcm.localPort());
        if (control.localPort() != NetworkSettings.controlPort(this)
                || pcm.localPort() != NetworkSettings.pcmPort(this)) {
            BridgeLog.info("vowlan_preferred_port_occupied control_port=" + control.localPort()
                    + " pcm_port=" + pcm.localPort());
        }
        retryAdvertisement();
        BridgeLog.info("vowlan_ready hotspot=" + host + " control_port=" + control.localPort()
                + " pcm_port=" + pcm.localPort());
    }

    private String advertisedLocalHost() {
        try {
            ConnectivityManager manager = getSystemService(ConnectivityManager.class);
            if (manager == null) return activeHotspot;
            List<String> wifiClients = new ArrayList<>();
            for (Network network : manager.getAllNetworks()) {
                NetworkCapabilities caps = manager.getNetworkCapabilities(network);
                LinkProperties properties = manager.getLinkProperties(network);
                if (caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
                        && properties != null && properties.getInterfaceName() != null)
                    wifiClients.add(properties.getInterfaceName());
            }
            List<String> hosts = new ArrayList<>();
            List<String> names = new ArrayList<>();
            Enumeration<NetworkInterface> interfaces = NetworkInterface.getNetworkInterfaces();
            while (interfaces.hasMoreElements()) {
                NetworkInterface item = interfaces.nextElement();
                if (!item.isUp()) continue;
                Enumeration<InetAddress> addresses = item.getInetAddresses();
                while (addresses.hasMoreElements()) {
                    InetAddress address = addresses.nextElement();
                    String host = address.getHostAddress();
                    if (address instanceof Inet4Address && DIRECT_ROUTES.forHost(host) != null) {
                        hosts.add(host);
                        names.add(item.getName());
                    }
                }
            }
            return VoWLANListenerPlan.systemAdvertised(activeHotspot, hosts, names, wifiClients);
        } catch (Exception error) {
            BridgeLog.info("vowlan_advertisement_interface_fallback error=" + error.getClass().getSimpleName());
            return activeHotspot;
        }
    }

    private Map<String, DirectGatewayRoutes.Ports> localDiscoveryRoutes() throws Exception {
        Map<String, DirectGatewayRoutes.Ports> routes = new HashMap<>();
        Enumeration<NetworkInterface> interfaces = NetworkInterface.getNetworkInterfaces();
        while (interfaces.hasMoreElements()) {
            NetworkInterface item = interfaces.nextElement();
            if (!item.isUp() || item.isLoopback()) continue;
            Enumeration<InetAddress> addresses = item.getInetAddresses();
            while (addresses.hasMoreElements()) {
                InetAddress address = addresses.nextElement();
                String host = address.getHostAddress();
                DirectGatewayRoutes.Ports ports = DIRECT_ROUTES.forHost(host);
                if (address instanceof Inet4Address && ports != null
                        && VoWLANListenerPlan.isLocalInterface(item.getName(), host)) routes.put(host, ports);
            }
        }
        return routes;
    }

    private void advertise() {
        String advertisedHost = advertisedLocalHost();
        DirectGatewayRoutes.Ports ports = DIRECT_ROUTES.forHost(advertisedHost);
        if (ports == null) return;
        long epoch = advertisementEpoch.begin();
        NsdServiceInfo info = new NsdServiceInfo();
        String agentID = AndroidAgentIdentity.agentID(this);
        String kind = RuntimeMode.isStandalone(this) ? "standalone" : "avf";
        info.setServiceName("AirSIM-" + kind + "-" + agentID.substring(Math.max(0, agentID.length() - 8)));
        info.setServiceType("_airsim-vowlan._tcp.");
        info.setPort(ports.controlPort());
        info.setAttribute("v", "1");
        info.setAttribute("agent_id", agentID);
        info.setAttribute("agent_kind", kind);
        info.setAttribute("device_name", AndroidAgentIdentity.deviceName());
        info.setAttribute("manufacturer", android.os.Build.MANUFACTURER);
        info.setAttribute("model", android.os.Build.MODEL);
        info.setAttribute("host", advertisedHost);
        info.setAttribute("control_port", Integer.toString(ports.controlPort()));
        info.setAttribute("pcm_port", Integer.toString(ports.pcmPort()));
        BridgeLog.info("vowlan_advertised host=" + advertisedHost + " primary=" + activeHotspot);
        String altHost = null;
        int altControl = -1;
        int altPcm = -1;
        synchronized (this) {
            for (Map.Entry<String, ExtraGateway> entry : extraGateways.entrySet()) {
                if (!VoWLANNetworkPolicy.isOverlayIPv4(entry.getKey())) continue;
                altHost = entry.getKey();
                altControl = entry.getValue().control().localPort();
                altPcm = entry.getValue().pcm().localPort();
                break;
            }
        }
        if (altHost != null && altControl > 0 && altPcm > 0) {
            info.setAttribute("alt_host", altHost);
            info.setAttribute("alt_control_port", Integer.toString(altControl));
            info.setAttribute("alt_pcm_port", Integer.toString(altPcm));
        }
        info.setAttribute("caps", "control,pcm");
        advertisement = new NsdManager.RegistrationListener() {
            @Override public void onServiceRegistered(NsdServiceInfo ignored) {
                advertisementEpoch.completed(epoch, true);
            }
            @Override public void onRegistrationFailed(NsdServiceInfo ignored, int code) {
                advertisementEpoch.completed(epoch, false);
                BridgeLog.info("vowlan_advertisement_failed code=" + code);
            }
            @Override public void onServiceUnregistered(NsdServiceInfo ignored) {}
            @Override public void onUnregistrationFailed(NsdServiceInfo ignored, int code) {}
        };
        getSystemService(NsdManager.class).registerService(info, NsdManager.PROTOCOL_DNS_SD, advertisement);
    }

    private void retryAdvertisement() {
        long now = android.os.SystemClock.elapsedRealtime();
        if (advertisementEpoch.isReady() || now < advertisementRetryAt) return;
        advertisementRetryAt = now + 15_000;
        advertisementEpoch.invalidate();
        NsdManager manager = getSystemService(NsdManager.class);
        if (advertisement != null && manager != null) {
            try { manager.unregisterService(advertisement); } catch (RuntimeException ignored) {}
        }
        advertisement = null;
        try { advertise(); }
        catch (RuntimeException error) { BridgeLog.error("vowlan_advertisement_failed_manual_available", error); }
    }

    private synchronized void stopPrimaryGateway() {
        advertisementEpoch.invalidate();
        if (advertisement != null) {
            try { getSystemService(NsdManager.class).unregisterService(advertisement); }
            catch (IllegalArgumentException ignored) {}
            advertisement = null;
        }
        try { if (control != null) control.close(); } catch (Exception ignored) {}
        try { if (pcm != null) pcm.close(); } catch (Exception ignored) {}
        control = null;
        pcm = null;
        advertisementRetryAt = 0;
        DIRECT_ROUTES.remove(activeHotspot);
        activeHotspot = "";
    }

    private synchronized boolean syncAdditionalGateways(List<Inet4Address> addresses, Inet4Address avf,
                                                         String nextPrimary) throws Exception {
        if (!running) return false;
        boolean changed = false;
        List<String> wanted = new ArrayList<>();
        for (Inet4Address address : addresses) wanted.add(address.getHostAddress());
        for (String host : new ArrayList<>(extraGateways.keySet())) {
            if (VoWLANListenerPlan.retainAdditional(host, wanted, nextPrimary)) continue;
            changed = true;
            ExtraGateway removed = extraGateways.remove(host);
            DirectCallOwnership.disconnectHost(host);
            DIRECT_ROUTES.remove(host);
            try { removed.control().close(); } catch (Exception ignored) {}
            try { removed.pcm().close(); } catch (Exception ignored) {}
        }
        for (Inet4Address address : addresses) {
            String host = address.getHostAddress();
            if (extraGateways.containsKey(host)) continue;
            VoWLANControlGateway nextControl = new VoWLANControlGateway(this);
            VoWLANPCMRelay nextPCM = new VoWLANPCMRelay(this);
            try {
                nextControl.start(address, NetworkSettings.controlPort(this));
                nextPCM.start(address, NetworkSettings.pcmPort(this),
                        new InetSocketAddress(avf, 7580));
            } catch (Exception error) {
                try { nextControl.close(); } catch (Exception ignored) {}
                try { nextPCM.close(); } catch (Exception ignored) {}
                throw error;
            }
            extraGateways.put(host, new ExtraGateway(nextControl, nextPCM));
            DIRECT_ROUTES.put(host, nextControl.localPort(), nextPCM.localPort());
            changed = true;
            BridgeLog.info("vowlan_additional_ready host=" + host + " control_port=" + nextControl.localPort()
                    + " pcm_port=" + nextPCM.localPort());
        }
        return changed;
    }

    private synchronized void stopGateways() {
        hotspotDiscovery.close();
        discoveryMulticast.close();
        stopPrimaryGateway();
        for (String host : new ArrayList<>(extraGateways.keySet())) {
            ExtraGateway removed = extraGateways.remove(host);
            DIRECT_ROUTES.remove(host);
            try { removed.control().close(); } catch (Exception ignored) {}
            try { removed.pcm().close(); } catch (Exception ignored) {}
        }
    }

    private synchronized boolean hasVoWLANCall() {
        return (control != null && control.ownsCall()) || (pcm != null && pcm.hasActiveSession())
                || extraGateways.values().stream().anyMatch(g -> g.control().ownsCall() || g.pcm().hasActiveSession());
    }

    private static List<Inet4Address> additionalAddresses() throws Exception {
        List<Inet4Address> addresses = new ArrayList<>();
        // Required for Tailscale's userspace TCP proxy; not a wildcard listener.
        addresses.add((Inet4Address) InetAddress.getByName("127.0.0.1"));
        Enumeration<NetworkInterface> interfaces = NetworkInterface.getNetworkInterfaces();
        while (interfaces.hasMoreElements()) {
            NetworkInterface item = interfaces.nextElement();
            if (!item.isUp()) continue;
            Enumeration<InetAddress> values = item.getInetAddresses();
            while (values.hasMoreElements()) {
                InetAddress value = values.nextElement();
                if (value instanceof Inet4Address ipv4
                        && (VoWLANNetworkPolicy.isOverlayInterface(item.getName(), ipv4.getHostAddress())
                            || VoWLANListenerPlan.isLocalInterface(item.getName(), ipv4.getHostAddress()))) {
                    if (!addresses.contains(ipv4)) addresses.add(ipv4);
                }
            }
        }
        return addresses;
    }

    private void diagnosticState(Inet4Address hotspot, Inet4Address avf, boolean paired,
                                 boolean agentReady, boolean pcmReady, boolean dialerRoleHeld) {
        String value = "hotspot=" + address(hotspot) + " avf=" + address(avf) + " paired=" + paired
                + " agent_ready=" + agentReady + " pcm_ready=" + pcmReady
                + " dialer_role=" + dialerRoleHeld;
        currentDiagnosticState = value;
        if (!value.equals(lastDiagnosticState)) {
            lastDiagnosticState = value;
            BridgeLog.info("vowlan_state " + value);
        }
    }

    private static String address(InetAddress address) {
        return address == null ? "missing" : address.getHostAddress();
    }

    private static Inet4Address findAddress(boolean hotspot) throws Exception {
        Inet4Address wifiFallback = null;
        Enumeration<NetworkInterface> interfaces = NetworkInterface.getNetworkInterfaces();
        while (interfaces.hasMoreElements()) {
            NetworkInterface item = interfaces.nextElement();
            if (!item.isUp() || item.isLoopback()) continue;
            Enumeration<InetAddress> addresses = item.getInetAddresses();
            while (addresses.hasMoreElements()) {
                InetAddress address = addresses.nextElement();
                if (!(address instanceof Inet4Address value)) continue;
                if (hotspot && VoWLANNetworkPolicy.isHotspotInterface(item.getName(), value.getHostAddress())) return value;
                if (hotspot && wifiFallback == null
                        && VoWLANNetworkPolicy.isVoWLANInterface(item.getName(), value.getHostAddress())) {
                    wifiFallback = value;
                }
                if (!hotspot && "avf_tap_fixed".equals(item.getName())) return value;
            }
        }
        return hotspot ? wifiFallback : null;
    }

    private static boolean portOpen(InetAddress address, int port) {
        try (Socket socket = new Socket()) {
            socket.connect(new InetSocketAddress(address, port), 500);
            return true;
        } catch (Exception error) {
            BridgeLog.debug("pcm_probe_failed address=" + address.getHostAddress() + " port=" + port
                    + " error=" + error.getClass().getSimpleName());
            return false;
        }
    }

    private void update(String detail) {
        long now = System.currentTimeMillis();
        if (!notificationGate.shouldPublish(detail, now)) return;
        getSystemService(android.app.NotificationManager.class).notify(
                BridgeNotification.VOWLAN_ID, BridgeNotification.vowlan(this, detail));
        notificationGate.published(detail, now);
    }

    @Override public void onDestroy() {
        BridgeLog.info("vowlan_service_destroyed");
        currentDiagnosticState = "服务已停止";
        running = false;
        if (instance == this) instance = null;
        START_GATE.destroyed(this);
        networkRecovery.close();
        if (connectivity != null && networkCallback != null) {
            try { connectivity.unregisterNetworkCallback(networkCallback); } catch (RuntimeException ignored) {}
        }
        networkCallback = null;
        synchronized (networkSignal) { networkSignal.notifyAll(); }
        worker.shutdownNow();
        stopGateways();
        super.onDestroy();
    }
}
