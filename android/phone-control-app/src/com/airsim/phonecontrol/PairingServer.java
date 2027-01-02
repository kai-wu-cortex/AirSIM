package com.airsim.phonecontrol;

import android.content.Context;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;

import org.json.JSONObject;

import java.io.BufferedInputStream;
import java.io.ByteArrayOutputStream;
import java.io.Closeable;
import java.io.IOException;
import java.io.OutputStream;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.NetworkInterface;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.Enumeration;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;

public final class PairingServer implements Closeable {
    public interface Listener {
        void onStarted(String code, String address, long expiresAtMillis);
        void onSaved(boolean localMode, boolean smsKeySaved, boolean gatewayListening);
        void onFailed(String message);
        default void onNearbyAvailable(String sessionID, int port, long expiresAtMillis) {}
        default void onNearbyConfirmation(String digits, java.util.function.Consumer<Boolean> respond) {
            respond.accept(false);
        }
        default void onNearbyDismissed() {}
        default void onNearbyFinished() {}
    }

    private static final int MAX_HEADERS = 8_192;
    private static final int MAX_BODY = 32_768;
    private final Context context;
    private final Listener listener;
    private final NearbyPairingApproval nearby;
    private final ExecutorService executor = Executors.newSingleThreadExecutor();
    private final ScheduledExecutorService timer = Executors.newSingleThreadScheduledExecutor();
    private volatile ServerSocket socket;
    private volatile boolean closed;
    private long registrationRetryAt;
    private volatile NsdManager.RegistrationListener registration;
    // The expiry timer must remain independent of blocking per-interface registrations.
    private final ScheduledExecutorService discoveryWorker = Executors.newSingleThreadScheduledExecutor();
    private final PairingDiscoveryPublisher interfaceDiscovery = new PairingDiscoveryPublisher();

    public PairingServer(Context context, Listener listener) {
        this.context = context.getApplicationContext();
        this.listener = listener;
        nearby = new NearbyPairingApproval(android.os.SystemClock::elapsedRealtime,
                new NearbyPairingApproval.Prompt() {
                    public void show(String digits, java.util.function.Consumer<Boolean> respond) {
                        listener.onNearbyConfirmation(digits, respond);
                    }
                    public void dismiss() { listener.onNearbyDismissed(); }
                });
    }

    public synchronized void setNearbyEnabled(boolean enabled) {
        nearby.setEnabled(enabled && !closed);
    }

    public void start() {
        executor.execute(() -> {
            try {
                PairingSession created = PairingSession.create(System.currentTimeMillis());
                ServerSocket server = bindPreferred(context);
                server.setReuseAddress(true);
                socket = server;
                if (closed) return;
                int port = server.getLocalPort();
                String address;
                try { address = manualAddresses(port); }
                catch (IOException | RuntimeException error) {
                    BridgeLog.info("pairing_address_scan_failed reason=" + error.getClass().getSimpleName());
                    address = "配对端口 " + port;
                }
                if (closed) return;
                listener.onStarted(created.code(), address, created.expiresAtMillis());
                listener.onNearbyAvailable(created.id(), port, created.expiresAtMillis());
                timer.scheduleWithFixedDelay(nearby::expire, 1, 1, TimeUnit.SECONDS);
                timer.schedule(() -> {
                    try { if (!closed) listener.onFailed("配对窗口已过期"); }
                    finally { closeQuietly(); }
                }, Math.max(0L, created.expiresAtMillis() - System.currentTimeMillis()), TimeUnit.MILLISECONDS);
                discoveryWorker.scheduleWithFixedDelay(() -> {
                    if (closed || server.isClosed()) return;
                    try {
                        retryAdvertisement(port, created);
                        interfaceDiscovery.sync(context, port, created, RuntimeMode.isStandalone(context));
                    } catch (RuntimeException error) {
                        // A thrown periodic task is never scheduled again by ScheduledExecutorService.
                        BridgeLog.info("pairing_discovery_refresh_failed reason=" + error.getClass().getSimpleName());
                    }
                }, 0, 2, TimeUnit.SECONDS);
                while (!server.isClosed() && System.currentTimeMillis() <= created.expiresAtMillis()) {
                    try (Socket peer = server.accept()) {
                        if (handle(peer, created)) break;
                    } catch (Exception error) {
                        if (server.isClosed()) break;
                        BridgeLog.info("pairing_peer_failed reason=" + error.getClass().getSimpleName());
                    }
                }
            } catch (Exception error) {
                if (!closed) {
                    BridgeLog.info("pairing_server_failed reason=" + error.getClass().getSimpleName());
                    listener.onFailed(safeMessage(error));
                }
            } finally {
                closeQuietly();
            }
        });
    }

    boolean handle(Socket peer, PairingSession created) throws Exception {
        peer.setSoTimeout(8_000);
        InetAddress remote = peer.getInetAddress();
        NetworkInterface localNetwork = NetworkInterface.getByInetAddress(peer.getLocalAddress());
        if (!VoWLANNetworkPolicy.permitsPairingPeer(remote, peer.getLocalAddress(),
                localNetwork == null ? null : localNetwork.getName())) {
            BridgeLog.info("pairing_claim_rejected reason=non_private_peer"
                    + " remote_family=" + (remote instanceof java.net.Inet6Address ? "ipv6" : "ipv4")
                    + " remote_link_local=" + remote.isLinkLocalAddress()
                    + " local_link_local=" + peer.getLocalAddress().isLinkLocalAddress()
                    + " interface=" + (localNetwork == null ? "unknown" : VoWLANListenerPlan.interfaceLabel(localNetwork.getName())));
            respond(peer, 403, "{\"error\":\"private_network_required\"}");
            return false;
        }
        BufferedInputStream input = new BufferedInputStream(peer.getInputStream());
        byte[] headers = readHeaders(input);
        String headerText = new String(headers, StandardCharsets.US_ASCII);
        String[] lines = headerText.split("\\r\\n");
        if (closed || System.currentTimeMillis() >= created.expiresAtMillis()) {
            respond(peer, 410, "{\"error\":\"pairing_expired\"}");
            return true;
        }
        boolean localWiFi = remote instanceof Inet4Address && remote.isSiteLocalAddress()
                && peer.getLocalAddress() instanceof Inet4Address && peer.getLocalAddress().isSiteLocalAddress()
                && localNetwork != null && VoWLANListenerPlan.isLocalInterface(
                        localNetwork.getName(), peer.getLocalAddress().getHostAddress());
        if (lines.length > 0 && "GET /pair/v1/info HTTP/1.1".equals(lines[0])) {
            // Same public, short-lived material as Bonjour TXT. Never reveal code or credentials.
            JSONObject info = new JSONObject().put("product", "airsim-pair").put("version", 1)
                    .put("session_id", created.id()).put("server_public_key", PairingCrypto.base64URL(created.publicKey()))
                    .put("expires_at", created.expiresAtMillis())
                    .put("server_time", System.currentTimeMillis());
            // Only the Standalone Agent keeps an E2E SMS key; the AVF Linux Agent cannot (issue #24).
            JSONObject capabilities = RuntimeMode.isStandalone(context) ? E2EPairingKey.capabilities() : new JSONObject();
            if (localWiFi && nearby.enabled()) capabilities.put("near", 1);
            info.put("capabilities", capabilities.put("pairing_client_id", 1));
            respond(peer, 200, info.toString());
            return false;
        }
        String path = lines.length == 0 ? "" : lines[0];
        boolean comparing = "POST /pair/v1/nearby/begin HTTP/1.1".equals(path)
                || "POST /pair/v1/nearby/check HTTP/1.1".equals(path)
                || "POST /pair/v1/nearby/cancel HTTP/1.1".equals(path);
        if (!comparing && !"POST /pair/v1/claim HTTP/1.1".equals(path)) {
            BridgeLog.info("pairing_claim_rejected reason=route");
            respond(peer, 404, "{\"error\":\"not_found\"}");
            return false;
        }
        int length = contentLength(lines);
        byte[] body = readExactly(input, length);
        JSONObject claim = new JSONObject(new String(body, StandardCharsets.UTF_8));
        if (claim.optInt("version") != 1 || !created.id().equals(claim.optString("session_id"))) {
            BridgeLog.info("pairing_claim_rejected reason=session");
            respond(peer, 400, "{\"error\":\"invalid_session\"}");
            return false;
        }
        boolean byProximity = claim.optBoolean("nearby", false);
        String link = remote.getHostAddress() + "/" + peer.getLocalAddress().getHostAddress();
        if (closed || System.currentTimeMillis() >= created.expiresAtMillis()) {
            respond(peer, 410, "{\"error\":\"pairing_expired\"}");
            return true;
        }
        if (comparing || byProximity) {
            if (!localWiFi || !nearby.enabled()) {
                respond(peer, 403, "{\"error\":\"nearby_unavailable\"}");
                return false;
            }
            if (VoWLANGatewayService.busyForPairing()) {
                nearby.setEnabled(false);
                respond(peer, 409, "{\"error\":\"call_in_progress\"}");
                return false;
            }
        }
        byte[] plaintext;
        try {
            if (comparing) {
                JSONObject reply = new JSONObject();
                if (path.equals("POST /pair/v1/nearby/begin HTTP/1.1")) {
                    byte[] key = nearby.begin(link, created.id(), PairingCrypto.decodeBase64URL(claim.getString("commitment")));
                    if (key != null) reply.put("server_public_key", PairingCrypto.base64URL(key));
                    else reply.put("status", "busy");
                } else {
                    byte[] client = PairingCrypto.decodeBase64URL(claim.getString("client_public_key"));
                    if (path.equals("POST /pair/v1/nearby/cancel HTTP/1.1")) {
                        nearby.cancel(link, created.id(), client);
                        reply.put("status", "cancelled");
                    } else {
                        reply.put("status", nearby.check(link, created.id(), client));
                    }
                }
                respond(peer, 200, reply.toString());
                return false;
            }
            plaintext = byProximity ? nearby.claim(link, created.id(),
                    PairingCrypto.decodeBase64URL(claim.getString("client_public_key")),
                    PairingCrypto.decodeBase64URL(claim.getString("sealed_registration")))
                    : created.claim(
                    PairingCrypto.decodeBase64URL(claim.getString("client_public_key")),
                    PairingCrypto.decodeBase64URL(claim.getString("sealed_registration")),
                    System.currentTimeMillis());
        } catch (GeneralSecurityException | IllegalArgumentException error) {
            BridgeLog.info("pairing_claim_rejected reason=authentication");
            respond(peer, 401, "{\"error\":\"pairing_auth_failed\"}");
            return false;
        }
        try {
            setNearbyEnabled(false);
            listener.onNearbyFinished();
            // A call may start after the code was shown. Check only an authenticated
            // claim, before the first registration, SMS or VoWLAN credential write.
            // Even legacy clients update the shared Agent registration.
            if (VoWLANGatewayService.busyForPairing()) {
                BridgeLog.info("pairing_claim_deferred reason=call_in_progress");
                respond(peer, 409, "{\"error\":\"call_in_progress\"}");
                listener.onFailed("正在通话，已保留原配对。请在通话结束后重新打开配对窗口。");
                return true;
            }
            String registrationJSON = new String(plaintext, StandardCharsets.UTF_8);
            JSONObject registration = new JSONObject(registrationJSON);
            String vowlanSecret = registration.optString("vowlan_secret", "");
            if (vowlanSecret.isEmpty()) throw new GeneralSecurityException("VoWLAN secret missing");
            // Removed in every mode before registerPairing: neither store nor the Relay may see it.
            byte[] e2eKey = E2EPairingKey.take(registration, RuntimeMode.isStandalone(context));
            if (StandaloneAgentStore.isPrivate(registration)) {
                if (e2eKey == null || RelayEgressGate.shared.isBlocked())
                    throw new GeneralSecurityException("private SMS key and cloud permission required");
                registration.put("private_pairing", VoWLANPairingStore.pairingID(vowlanSecret));
            }
            String clientHash = VoWLANPairingStore.takeClientHash(registration);
            registration.put("android_agent_id", AndroidAgentIdentity.agentID(context));
            registration.put("android_device_name", AndroidAgentIdentity.deviceName());
            registration.put("android_manufacturer", android.os.Build.MANUFACTURER);
            registration.put("android_model", android.os.Build.MODEL);
            registration.put("android_phone_number", AndroidAgentIdentity.phoneNumber(context));
            registration.put("android_agent_kind", RuntimeMode.isStandalone(context) ? "standalone" : "avf");
            // VoWLAN HMAC 密钥只属于 Android 热点网关。Linux Agent 的 Push
            // 注册结构使用严格 JSON 解码，且无须接触该密钥，因此转发前必须移除。
            registration.remove("vowlan_secret");
            if (e2eKey != null && !registration.optBoolean("local_mode", false)) {
                StandaloneAgentStore.validateRegistration(registration);
                E2EKeyStore.prepareEncryptedPairing(context, registration.optString("device_id"), registration.optString("relay_url"));
            }
            String agentResponse = new AgentClient(context).registerPairing(registration.toString());
            JSONObject response = new JSONObject(agentResponse)
                    .put("agent_id", AndroidAgentIdentity.agentID(context))
                    // Display hint only. It does not establish identity or reachability.
                    .put("device_name", AndroidAgentIdentity.deviceName());
            VoWLANPairingStore.saveEncoded(context, vowlanSecret, clientHash);
            boolean localMode = registration.optBoolean("local_mode", false);
            if (!localMode) {
                String deviceID = registration.optString("device_id", "");
                String relayURL = registration.optString("relay_url", "");
                if (e2eKey != null) {
                    E2EKeyStore.saveForPairing(context, deviceID, relayURL, e2eKey,
                            StandaloneAgentStore.isPrivate(registration) ? null : VoWLANPairingStore.pairingID(vowlanSecret));
                    BridgeLog.info("e2e_sms_key_saved");
                } else if (E2EKeyStore.remove(context, deviceID, relayURL)) {
                    // Each pairing replaces the key; a pairing without one turns encryption off.
                    BridgeLog.info("e2e_sms_key_cleared");
                }
            }
            byte[] acknowledgementSecret = PairingCrypto.decodeBase64URL(vowlanSecret);
            try {
                response.put("registration_proof", DirectGatewayRoutes.pairingAcknowledgement(
                        acknowledgementSecret, created.id(), claim.getString("client_public_key"),
                        AndroidAgentIdentity.agentID(context), plaintext));
            } finally { java.util.Arrays.fill(acknowledgementSecret, (byte) 0); }
            BridgeLog.info("vowlan_pairing_client_saved clients="
                    + VoWLANPairingStore.records(context).size());
            VoWLANGatewayService.start(context);
            boolean gatewayListening = !VoWLANGatewayService.localListeners().isEmpty();
            boolean manual = claim.optBoolean("want_direct_route", false);
            String method = byProximity ? "nearby" : manual ? "manual_ip" : "bonjour";
            BridgeLog.info("pairing_authenticated method=" + method
                    + " interface=" + (localNetwork == null ? "unknown" : VoWLANListenerPlan.interfaceLabel(localNetwork.getName()))
                    + " family=" + (remote instanceof java.net.Inet6Address ? "ipv6" : "ipv4"));
            if (manual) {
                // Return the live gateway on this exact pairing interface, never guessed ports.
                DirectGatewayRoutes.Ports ports = awaitDirectRoute(peer.getLocalAddress().getHostAddress());
                gatewayListening = ports != null;
                if (ports == null) {
                    BridgeLog.info("pairing_direct_gateway_unavailable state=no_listener_on_pairing_interface");
                    // Older clients require a route proof before accepting a manual pairing.
                    // New clients can save the signed receipt and discover a gateway later.
                    if (clientHash.isEmpty()) {
                        respond(peer, 200, response.toString());
                        listener.onFailed("密钥已保存，但直连网关未就绪，尚未完成手动配对。"
                                + "请检查默认电话应用和 Shizuku/PCM 桥，待网关就绪后重新打开配对窗口。\n"
                                + VoWLANGatewayService.currentDiagnosticState());
                        return true;
                    }
                } else {
                    byte[] secret = PairingCrypto.decodeBase64URL(vowlanSecret);
                    try {
                        String agentID = AndroidAgentIdentity.agentID(context);
                        response.put("control_port", ports.controlPort()).put("pcm_port", ports.pcmPort());
                        response.put("route_proof", DirectGatewayRoutes.proof(secret, created.id(),
                                claim.getString("client_public_key"), agentID, ports.controlPort(), ports.pcmPort()));
                    } finally { java.util.Arrays.fill(secret, (byte) 0); }
                }
            }
            respond(peer, 200, response.toString());
            BridgeLog.info("pairing_saved method=" + method
                    + " gateway_listening=" + gatewayListening + " local_mode=" + localMode);
            listener.onSaved(localMode, !localMode && e2eKey != null, gatewayListening);
            return true;
        } finally {
            java.util.Arrays.fill(plaintext, (byte) 0);
        }
    }

    /**
     * Preferred pairing port is user-configurable; a busy or restricted port
     * falls back to an ephemeral one because Bonjour/manual text advertises it.
     */
    private static ServerSocket bindPreferred(Context context) throws IOException {
        int preferred = NetworkSettings.pairingPort(context);
        if (preferred > 0) {
            ServerSocket socket = null;
            try {
                socket = new ServerSocket();
                socket.setReuseAddress(true);
                socket.bind(new InetSocketAddress(preferred));
                BridgeLog.info("pairing_preferred_port port=" + preferred);
                return socket;
            } catch (IOException error) {
                if (socket != null) try { socket.close(); } catch (IOException ignored) {}
                BridgeLog.info("pairing_preferred_port_busy port=" + preferred
                        + " reason=" + error.getClass().getSimpleName());
            }
        }
        return new ServerSocket(0);
    }

    private synchronized void retryAdvertisement(int port, PairingSession created) {
        long now = android.os.SystemClock.elapsedRealtime();
        if (closed || registration != null || now < registrationRetryAt
                || System.currentTimeMillis() >= created.expiresAtMillis()) return;
        registrationRetryAt = now + 15_000;
        try { advertise(port, created); }
        catch (RuntimeException error) {
            registration = null;
            BridgeLog.info("pairing_advertisement_failed_manual_available provider=nsd reason="
                    + error.getClass().getSimpleName() + " retry_ms=15000");
        }
    }

    private void advertise(int port, PairingSession created) {
        NsdManager manager = context.getSystemService(NsdManager.class);
        NsdServiceInfo info = new NsdServiceInfo();
        // Android NSD 的注销是异步的；用户快速重开窗口时固定服务名可能仍被
        // 系统占用并返回 ALREADY_ACTIVE。会话短 ID 保证每个一次性窗口唯一。
        info.setServiceName("AirSIM-Samsung-" + created.id().substring(0, 8));
        info.setServiceType("_airsim-pair._tcp.");
        info.setPort(port);
        PairingDiscoveryPublisher.attributes(created, RuntimeMode.isStandalone(context))
                .forEach((key, value) -> info.setAttribute(key, value));
        registration = new NsdManager.RegistrationListener() {
            @Override public void onServiceRegistered(NsdServiceInfo ignored) {
                if (registration == this) BridgeLog.info("pairing_advertisement_registered provider=nsd");
            }
            @Override public void onRegistrationFailed(NsdServiceInfo ignored, int code) {
                synchronized (PairingServer.this) {
                    if (registration != this) return;
                    registration = null;
                    registrationRetryAt = android.os.SystemClock.elapsedRealtime() + 15_000;
                }
                BridgeLog.info("pairing_advertisement_failed nsd_error=" + code + " provider=nsd retry_ms=15000");
            }
            @Override public void onServiceUnregistered(NsdServiceInfo ignored) {}
            @Override public void onUnregistrationFailed(NsdServiceInfo ignored, int code) {
                BridgeLog.info("pairing_advertisement_unregister_failed nsd_error=" + code);
            }
        };
        manager.registerService(info, NsdManager.PROTOCOL_DNS_SD, registration);
    }

    private static byte[] readHeaders(BufferedInputStream input) throws IOException {
        ByteArrayOutputStream output = new ByteArrayOutputStream();
        int state = 0;
        while (output.size() < MAX_HEADERS) {
            int value = input.read();
            if (value < 0) throw new IOException("请求头不完整");
            output.write(value);
            state = (state == 0 && value == '\r') ? 1
                    : (state == 1 && value == '\n') ? 2
                    : (state == 2 && value == '\r') ? 3
                    : (state == 3 && value == '\n') ? 4 : 0;
            if (state == 4) return output.toByteArray();
        }
        throw new IOException("请求头过大");
    }

    private static int contentLength(String[] lines) throws IOException {
        for (String line : lines) {
            if (line.regionMatches(true, 0, "Content-Length:", 0, 15)) {
                int value;
                try { value = Integer.parseInt(line.substring(15).trim()); }
                catch (NumberFormatException error) { throw new IOException("Content-Length 无效", error); }
                if (value < 1 || value > MAX_BODY) throw new IOException("请求体大小无效");
                return value;
            }
        }
        throw new IOException("缺少 Content-Length");
    }

    private static byte[] readExactly(BufferedInputStream input, int length) throws IOException {
        byte[] output = new byte[length];
        int offset = 0;
        while (offset < length) {
            int count = input.read(output, offset, length - offset);
            if (count < 0) throw new IOException("请求体不完整");
            offset += count;
        }
        return output;
    }

    private static void respond(Socket peer, int status, String json) throws IOException {
        byte[] body = json.getBytes(StandardCharsets.UTF_8);
        String reason = status == 200 ? "OK" : "Error";
        byte[] headers = ("HTTP/1.1 " + status + " " + reason + "\r\nContent-Type: application/json\r\n" +
                "Content-Length: " + body.length + "\r\nConnection: close\r\n\r\n").getBytes(StandardCharsets.US_ASCII);
        OutputStream output = peer.getOutputStream();
        output.write(headers);
        output.write(body);
        output.flush();
    }

    static String preferredPrivateIPv4() throws IOException {
        List<NetworkInterface> interfaces = new ArrayList<>();
        Enumeration<NetworkInterface> enumeration = NetworkInterface.getNetworkInterfaces();
        while (enumeration.hasMoreElements()) interfaces.add(enumeration.nextElement());
        interfaces.sort(Comparator.comparingInt(item -> interfacePriority(item.getName())));
        for (NetworkInterface item : interfaces) {
            if (!item.isUp() || item.isLoopback()) continue;
            Enumeration<InetAddress> addresses = item.getInetAddresses();
            while (addresses.hasMoreElements()) {
                InetAddress address = addresses.nextElement();
                String host = address.getHostAddress();
                if (address instanceof Inet4Address && address.isSiteLocalAddress() && !host.startsWith("10.185.5.")) return host;
            }
        }
        throw new IOException("未找到 VoWLAN IPv4 地址，请连接 Wi-Fi 或开启移动热点");
    }

    private static DirectGatewayRoutes.Ports awaitDirectRoute(String localHost) throws InterruptedException {
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(12);
        do {
            DirectGatewayRoutes.Ports ports = VoWLANGatewayService.DIRECT_ROUTES.forHost(localHost);
            if (ports != null) return ports;
            Thread.sleep(100);
        } while (System.nanoTime() < deadline);
        return null;
    }

    private static String manualAddresses(int port) throws IOException {
        List<String> values = new ArrayList<>();
        Enumeration<NetworkInterface> interfaces = NetworkInterface.getNetworkInterfaces();
        while (interfaces.hasMoreElements()) {
            NetworkInterface item = interfaces.nextElement();
            if (!item.isUp() || item.isLoopback()) continue;
            Enumeration<InetAddress> addresses = item.getInetAddresses();
            while (addresses.hasMoreElements()) {
                InetAddress value = addresses.nextElement();
                if (!(value instanceof Inet4Address)) continue;
                String host = value.getHostAddress();
                if (VoWLANNetworkPolicy.isOverlayInterface(item.getName(), host)) values.add("VPN " + host + ":" + port);
                else if (VoWLANNetworkPolicy.isVoWLANInterface(item.getName(), host)) values.add("局域网 " + host + ":" + port);
            }
        }
        values.add("Tailscale：填写本机在 Tailscale 中的 IPv4；配对端口 " + port);
        return String.join("\n", values);
    }

    private static int interfacePriority(String name) {
        if (name.startsWith("swlan") || name.startsWith("ap")) return 0;
        if (name.startsWith("wlan")) return 1;
        return 2;
    }

    private static String safeMessage(Exception error) {
        String message = error.getMessage();
        return message == null || message.isBlank() ? error.getClass().getSimpleName() : message;
    }

    private void closeQuietly() {
        try { close(); } catch (IOException ignored) {}
    }

    @Override public void close() throws IOException {
        interfaceDiscovery.cancel();
        NsdManager.RegistrationListener active;
        synchronized (this) {
            closed = true;
            nearby.setEnabled(false);
            active = registration;
            registration = null;
        }
        if (active != null) {
            try { context.getSystemService(NsdManager.class).unregisterService(active); }
            catch (RuntimeException error) {
                BridgeLog.info("pairing_advertisement_unregister_failed reason=" + error.getClass().getSimpleName());
            }
        }
        ServerSocket activeSocket = socket;
        try {
            if (activeSocket != null && !activeSocket.isClosed()) activeSocket.close();
        } finally {
            timer.shutdownNow();
            synchronized (discoveryWorker) {
                if (!discoveryWorker.isShutdown()) {
                    discoveryWorker.execute(interfaceDiscovery::close);
                    discoveryWorker.shutdown();
                }
            }
            executor.shutdown();
        }
    }
}
