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
    private record WifiLink(String name, List<String> hosts) {}
    private final Map<Network, WifiLink> wifiNetworks = new HashMap<>();
    private final HotspotDiscoveryPublisher hotspotDiscovery = new HotspotDiscoveryPublisher();
    private final DiscoveryMulticastLease discoveryMulticast = new DiscoveryMulticastLease();
    // Registering/closing JmDNS can block. Never wait for it on the UI or gateway thread.
    private final ExecutorService discoveryWorker = Executors.newSingleThreadExecutor();
    private volatile Map<String, DirectGatewayRoutes.Ports> desiredRoutes = Map.of();
    private volatile long discoveryGeneration;
    private final java.util.concurrent.atomic.AtomicBoolean discoveryQueued = new java.util.concurrent.atomic.AtomicBoolean();
    private final Object networkSignal = new Object();
    private boolean networkWakeRequested;
    private ConnectivityManager connectivity;
    private ConnectivityManager.NetworkCallback networkCallback;
    static final DirectGatewayRoutes DIRECT_ROUTES = new DirectGatewayRoutes();
    private final VoWLANGatewaySet gateways = new VoWLANGatewaySet(DIRECT_ROUTES);
    private volatile VoWLANGatewaySet.Announcement published;
    private volatile boolean reloadRequested;
    private record ListenerPair(VoWLANControlGateway control, VoWLANPCMRelay pcm)
            implements VoWLANGatewaySet.Gateway {
        public int controlPort() { return control.localPort(); }
        public int pcmPort() { return pcm.localPort(); }
        public boolean ownsCall() { return control.ownsCall() || pcm.hasActiveSession(); }
        public void close() {
            try { control.close(); } catch (Exception ignored) {}
            try { pcm.close(); } catch (Exception ignored) {}
        }
    }
    private volatile NsdManager.RegistrationListener advertisement;
    private final VoWLANAdvertisementEpoch advertisementEpoch = new VoWLANAdvertisementEpoch();
    private volatile long advertisementRetryAt;
    private String lastDiagnosticState = "";
    private static volatile String currentDiagnosticState = "尚未检查";

    static String currentDiagnosticState() {
        return currentDiagnosticState;
    }

    static boolean busyForPairing() {
        VoWLANGatewayService service = instance;
        return !CallRepository.firstId().isEmpty() || RemoteAudioSessionRegistry.active()
                || (service != null && service.hasVoWLANCall());
    }

    static String localListeners() {
        VoWLANGatewayService service = instance;
        VoWLANGatewaySet.Announcement live = service == null ? null : service.published;
        if (live == null || live.primary() == null) return "";
        return live.primary().host() + (live.lan() == null ? "" : " / " + live.lan().host());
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
            reloadRequested = true;
            if (hasVoWLANCall()) {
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
                    synchronized (this) {
                        discoveryGeneration++;
                        invalidateAdvertisementForNetworkChange();
                    }
                    BridgeLog.watchdog("vowlan_network_recovery action=republish_discovery sockets=preserved");
                }
                NetworkSnapshot network;
                try {
                    network = scanNetworks(RuntimeMode.isStandalone(this));
                } catch (java.net.SocketException error) {
                    // A failed enumeration isn't evidence that every interface disappeared.
                    BridgeLog.error("vowlan_interface_scan_failed", error);
                    waitForNetworkCycle(2_000);
                    continue;
                }
                Inet4Address avf = network.avf();
                boolean paired = VoWLANPairingStore.configured(this);
                RoleManager roleManager = getSystemService(RoleManager.class);
                boolean dialerRoleHeld = roleManager != null
                        && roleManager.isRoleAvailable(RoleManager.ROLE_DIALER)
                        && roleManager.isRoleHeld(RoleManager.ROLE_DIALER);
                boolean agentReady = false;
                boolean pcmReady = false;
                if (avf != null && paired && AppConfig.configured(this)) {
                    if (hasListeners()) {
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
                boolean background = BackgroundCalls.enabled(this);
                if (VoWLANNetworkPolicy.shouldAdvertise(
                        !network.addresses().isEmpty(), paired, agentReady, pcmReady, dialerRoleHeld, background)) {
                    syncGateways(network.addresses(), avf);
                    String local = localListeners();
                    update(background && hasListeners() && (!pcmReady || !BackgroundCalls.available(this))
                            ? "VoWLAN 短信可用 · 请检查后台通话授权及音频桥"
                            : !local.isEmpty() ? "VoWLAN 就绪 · " + local
                            : network.hasLocal() ? "局域网监听暂不可用，正在重试"
                            : hasListeners() ? "手动直连网关就绪 · 可通过 Tailscale 连接" : "VoWLAN 正在恢复");
                } else if (paired && agentReady && (dialerRoleHeld || background) && hasVoWLANCall()) {
                    update("通话控制保持连接 · PCM 音频桥待恢复");
                } else {
                    stopGateways();
                    update(!dialerRoleHeld && !background ? "请将 AirSIM 设为默认电话应用"
                            : !paired ? "VoWLAN 未配对"
                            : !network.hasLocal() ? "正在等待同网 Wi-Fi 或热点"
                            : !agentReady ? RuntimeMode.agentLabel(this) + " 尚未就绪" : "PCM 音频桥尚未就绪");
                }
                diagnosticState(avf, paired, agentReady, pcmReady, dialerRoleHeld);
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
            @Override public void onAvailable(Network network) { changed(network, null, false); }
            @Override public void onLost(Network network) { changed(network, null, true); }
            @Override public void onLinkPropertiesChanged(Network network, LinkProperties properties) {
                List<String> addresses = new ArrayList<>();
                for (android.net.LinkAddress address : properties.getLinkAddresses()) {
                    if (address.getAddress() instanceof Inet4Address) addresses.add(address.getAddress().getHostAddress());
                }
                java.util.Collections.sort(addresses);
                changed(network, new WifiLink(properties.getInterfaceName(), List.copyOf(addresses)), false);
            }
            private void changed(Network network, WifiLink link, boolean lost) {
                synchronized (wifiNetworks) {
                    if (!running) return;
                    if (lost) wifiNetworks.remove(network);
                    else if (link != null || !wifiNetworks.containsKey(network)) wifiNetworks.put(network, link);
                    List<String> signatures = new ArrayList<>();
                    for (var item : wifiNetworks.entrySet()) {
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

    private ListenerPair startListeners(Inet4Address address, Inet4Address avf) throws Exception {
        ListenerPair pair = new ListenerPair(new VoWLANControlGateway(this), new VoWLANPCMRelay(this));
        try {
            pair.control().start(address, NetworkSettings.controlPort(this));
            pair.pcm().start(address, NetworkSettings.pcmPort(this), new InetSocketAddress(avf, 7580));
        } catch (Exception error) {
            pair.close();
            throw error;
        }
        if (pair.controlPort() != NetworkSettings.controlPort(this) || pair.pcmPort() != NetworkSettings.pcmPort(this)) {
            BridgeLog.info("vowlan_preferred_port_occupied control_port=" + pair.controlPort()
                    + " pcm_port=" + pair.pcmPort());
        }
        BridgeLog.info("vowlan_ready interface=" + VoWLANListenerPlan.interfaceForHost(address.getHostAddress())
                + " control_port=" + pair.controlPort()
                + " pcm_port=" + pair.pcmPort());
        return pair;
    }

    private synchronized void syncGateways(List<VoWLANGatewaySet.Address> addresses, Inet4Address avf) {
        if (!running) return;
        if (reloadRequested && !gateways.hasCall()) {
            reloadRequested = false;
            stopGateways();
        }
        VoWLANGatewaySet.Announcement next = gateways.reconcile(addresses, ip -> startListeners(ip, avf),
                DirectCallOwnership::disconnectHost,
                (host, error) -> BridgeLog.info("vowlan_listener_failed interface=" + VoWLANListenerPlan.interfaceForHost(host)
                        + " reason=" + error.getClass().getSimpleName()));
        var live = VoWLANListenerPlan.liveRoutes(addresses, DIRECT_ROUTES);
        java.util.Set<String> clients = new java.util.HashSet<>();
        synchronized (wifiNetworks) {
            for (WifiLink link : wifiNetworks.values()) if (link != null) clients.addAll(link.hosts());
        }
        next = VoWLANListenerPlan.systemAnnouncement(next, live, clients);
        syncDiscovery(live);
        if (!next.equals(published)) {
            invalidateAdvertisementForNetworkChange();
            published = next;
        }
        if (next.primary() != null) retryAdvertisement(next);
    }

    // Called under the service lock. Revisit identical snapshots to retry failed interfaces.
    private void syncDiscovery(Map<String, DirectGatewayRoutes.Ports> routes) {
        if (discoveryWorker.isShutdown()) return;
        if (routes.isEmpty() && desiredRoutes.isEmpty()) return;
        if (routes.isEmpty()) discoveryGeneration++;
        desiredRoutes = routes;
        // Coalesce snapshots while a slow registration is running. The queued task always
        // consumes the latest state, including the final empty snapshot on shutdown.
        if (!discoveryQueued.compareAndSet(false, true)) return;
        discoveryWorker.execute(() -> {
            discoveryQueued.set(false);
            long generation = discoveryGeneration;
            var snapshot = desiredRoutes;
            if (!running || snapshot.isEmpty()) {
                try { hotspotDiscovery.close(); }
                finally { discoveryMulticast.close(); }
                return;
            }
            try {
                discoveryMulticast.acquire(this);
                hotspotDiscovery.sync(snapshot, AndroidAgentIdentity.agentID(this),
                        AndroidAgentIdentity.deviceName(), android.os.Build.MANUFACTURER, android.os.Build.MODEL,
                        RuntimeMode.isStandalone(this) ? "standalone" : "avf", generation,
                        () -> running && generation == discoveryGeneration && snapshot.equals(desiredRoutes));
            } catch (RuntimeException error) {
                BridgeLog.info("vowlan_interface_discovery_failed reason=" + error.getClass().getSimpleName());
            }
        });
    }

    private void advertise(VoWLANGatewaySet.Announcement live) {
        long epoch = advertisementEpoch.begin();
        NsdServiceInfo info = new NsdServiceInfo();
        String agentID = AndroidAgentIdentity.agentID(this);
        String kind = RuntimeMode.isStandalone(this) ? "standalone" : "avf";
        info.setServiceName("AirSIM-" + kind + "-" + agentID.substring(Math.max(0, agentID.length() - 8)));
        info.setServiceType("_airsim-vowlan._tcp.");
        info.setPort(live.primary().controlPort());
        info.setAttribute("v", "1");
        info.setAttribute("agent_id", agentID);
        info.setAttribute("agent_kind", kind);
        info.setAttribute("device_name", AndroidAgentIdentity.deviceName());
        info.setAttribute("manufacturer", android.os.Build.MANUFACTURER);
        info.setAttribute("model", android.os.Build.MODEL);
        live.writeTo((key, value) -> info.setAttribute(key, value));
        info.setAttribute("caps", "control,pcm");
        String label = VoWLANListenerPlan.interfaceForHost(live.primary().host());
        advertisement = new NsdManager.RegistrationListener() {
            @Override public void onServiceRegistered(NsdServiceInfo ignored) {
                if (advertisement != this) return;
                advertisementEpoch.completed(epoch, true);
                BridgeLog.info("vowlan_advertisement_registered provider=nsd interface=" + label);
            }
            @Override public void onRegistrationFailed(NsdServiceInfo ignored, int code) {
                if (advertisement != this) return;
                advertisementEpoch.completed(epoch, false);
                BridgeLog.info("vowlan_advertisement_failed nsd_error=" + code + " provider=nsd interface=" + label);
            }
            @Override public void onServiceUnregistered(NsdServiceInfo ignored) {}
            @Override public void onUnregistrationFailed(NsdServiceInfo ignored, int code) {
                BridgeLog.info("vowlan_advertisement_unregister_failed nsd_error=" + code);
            }
        };
        getSystemService(NsdManager.class).registerService(info, NsdManager.PROTOCOL_DNS_SD, advertisement);
    }

    private void retryAdvertisement(VoWLANGatewaySet.Announcement live) {
        long now = android.os.SystemClock.elapsedRealtime();
        if (advertisementEpoch.isReady() || now < advertisementRetryAt) return;
        advertisementRetryAt = now + 15_000;
        advertisementEpoch.invalidate();
        NsdManager manager = getSystemService(NsdManager.class);
        if (advertisement != null && manager != null) {
            try { manager.unregisterService(advertisement); } catch (RuntimeException ignored) {}
        }
        advertisement = null;
        try { advertise(live); }
        catch (RuntimeException error) {
            BridgeLog.info("vowlan_advertisement_failed_manual_available provider=nsd reason="
                    + error.getClass().getSimpleName() + " retry_ms=15000");
        }
    }

    private synchronized void stopGateways() {
        if (published != null) invalidateAdvertisementForNetworkChange();
        published = null;
        syncDiscovery(Map.of());
        gateways.stop();
    }

    private synchronized boolean hasVoWLANCall() { return gateways.hasCall(); }
    private synchronized boolean hasListeners() { return gateways.hasListeners(); }

    private record NetworkSnapshot(List<VoWLANGatewaySet.Address> addresses, Inet4Address avf) {
        boolean hasLocal() {
            return addresses.stream().anyMatch(a -> switch (a.kind()) {
                case HOTSPOT, WIFI, LAN -> true;
                case LOOPBACK, OVERLAY -> false;
            });
        }
    }

    private static NetworkSnapshot scanNetworks(boolean standalone) throws java.io.IOException {
        List<VoWLANGatewaySet.Address> addresses = new ArrayList<>();
        // Required for the Tailscale userspace TCP proxy. Never advertise this endpoint.
        Inet4Address loopback = (Inet4Address) InetAddress.getByName("127.0.0.1");
        addresses.add(new VoWLANGatewaySet.Address(loopback, VoWLANGatewaySet.Kind.LOOPBACK));
        Inet4Address avf = standalone ? loopback : null;
        Enumeration<NetworkInterface> interfaces = NetworkInterface.getNetworkInterfaces();
        while (interfaces.hasMoreElements()) {
            NetworkInterface item = interfaces.nextElement();
            if (!item.isUp() || item.isLoopback()) continue;
            Enumeration<InetAddress> values = item.getInetAddresses();
            while (values.hasMoreElements()) {
                if (!(values.nextElement() instanceof Inet4Address ip)) continue;
                if (!standalone && "avf_tap_fixed".equals(item.getName())) avf = ip;
                VoWLANGatewaySet.Address address = VoWLANGatewaySet.Address.local(item.getName(), ip);
                if (address != null) addresses.add(address);
            }
        }
        return new NetworkSnapshot(addresses, avf);
    }

    private void diagnosticState(Inet4Address avf, boolean paired, boolean agentReady,
                                 boolean pcmReady, boolean dialerRoleHeld) {
        VoWLANGatewaySet.Announcement live = published;
        String value = "hotspot=" + (live == null || live.primary() == null ? "missing" : live.primary().host())
                + " lan=" + (live == null || live.lan() == null ? "missing" : live.lan().host())
                + " avf=" + address(avf) + " paired=" + paired
                + " agent_ready=" + agentReady + " pcm_ready=" + pcmReady
                + " dialer_role=" + dialerRoleHeld;
        currentDiagnosticState = value;
        if (!value.equals(lastDiagnosticState)) {
            lastDiagnosticState = value;
            BridgeLog.info("vowlan_state primary=" + (live != null && live.primary() != null)
                    + " secondary=" + (live != null && live.lan() != null)
                    + " avf=" + (avf != null) + " paired=" + paired + " agent_ready=" + agentReady
                    + " pcm_ready=" + pcmReady + " dialer_role=" + dialerRoleHeld);
        }
    }

    private static String address(InetAddress address) {
        return address == null ? "missing" : address.getHostAddress();
    }

    private static boolean portOpen(InetAddress address, int port) {
        try (Socket socket = new Socket()) {
            socket.connect(new InetSocketAddress(address, port), 500);
            return true;
        } catch (Exception error) {
            BridgeLog.debug("pcm_probe_failed interface=" + VoWLANListenerPlan.interfaceForHost(address.getHostAddress())
                    + " port=" + port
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
        discoveryWorker.shutdown();
        super.onDestroy();
    }
}
