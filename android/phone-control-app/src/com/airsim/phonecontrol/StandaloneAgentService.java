package com.airsim.phonecontrol;

import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.IBinder;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.FileDescriptor;
import java.io.PrintWriter;
import java.net.URI;
import java.net.SocketTimeoutException;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** AVF-free foreground Agent: Relay registration, heartbeat and command execution. */
public final class StandaloneAgentService extends Service {
    private static final RelayEventQueue<String> CALL_EVENTS = new RelayEventQueue<>(RelayEgressGate.shared);
    private static final com.airsim.phonecontrol.ServiceStartGate START_GATE =
            new com.airsim.phonecontrol.ServiceStartGate();
    private static volatile StandaloneAgentService instance;
    private static final java.util.concurrent.atomic.AtomicBoolean manualHeartbeatRunning = new java.util.concurrent.atomic.AtomicBoolean();
    private final ExecutorService worker = Executors.newFixedThreadPool(3);
    private final RelayCommandRetryState smsTransport = new RelayCommandRetryState();
    private volatile CloudSMSStatus smsStatus;
    private record SMSSnapshot(RelayCommandConfiguration.Snapshot<JSONObject> configuration, long epoch,
                               RelayEgressGate.Generation generation, CloudSMSStatus status) {}
    // CallKit latency must not wait behind heartbeat/registration/command I/O.
    private final ExecutorService eventWorker = Executors.newSingleThreadExecutor();
    private final Object callEventLock = new Object();
    private final Set<String> completedCommands = new LinkedHashSet<>();
    private final NotificationUpdateGate notificationGate = new NotificationUpdateGate();
    private volatile boolean running;
    private StandaloneAgentStore store;
    private StandaloneRelayClient relay;
    private int syncedRegistrationHash;
    private final RelayRegistrationRecovery registrationRecovery = new RelayRegistrationRecovery();
    private final CloudCallRetryPolicy callEventRetry = new CloudCallRetryPolicy();
    private final RelayHeartbeatSchedule heartbeatSchedule = new RelayHeartbeatSchedule();
    private final CloudSMSUploader smsUploader = new CloudSMSUploader();
    private final java.util.concurrent.ScheduledExecutorService heartbeatWorker =
            Executors.newSingleThreadScheduledExecutor();
    private final java.util.concurrent.Semaphore commandWake = new java.util.concurrent.Semaphore(0);
    private volatile long registeredEpoch = -1, commandEpoch = -1, commandTransport = -1, commandProofAt;
    private volatile RelayStandbyMonitor standby;
    private long lastCommandPoll;
    private volatile StandaloneWebSocket commandSocket;
    private volatile boolean commandChannelConnected, privateCommand;
    private final RelayCommandRetryState commandRetry = new RelayCommandRetryState();
    private RelayCommandConfiguration<JSONObject> commandConfiguration;
    private final android.content.SharedPreferences.OnSharedPreferenceChangeListener commandPreferences =
            (preferences, key) -> {
                smsSnapshot();
                if (key == null || "registration".equals(key)) signal(RelayStandbyMonitor.Event.TICK);
            };

    public static void start(Context context) {
        try {
            START_GATE.request(() -> context.startForegroundService(
                    new Intent(context, StandaloneAgentService.class)) != null);
        } catch (RuntimeException error) { BridgeLog.error("standalone_agent_start_failed", error); }
    }

    /** Explicit user action; call off the UI thread. Never enables cloud or bypasses the gate. */
    static void sendManualHeartbeat() throws Exception {
        if (!manualHeartbeatRunning.compareAndSet(false, true))
            throw new IllegalStateException("心跳正在发送，请稍候");
        try { performManualHeartbeat(); }
        finally { manualHeartbeatRunning.set(false); }
    }

    private static void performManualHeartbeat() throws Exception {
        StandaloneAgentService active = instance;
        if (active == null || !active.running) throw new IllegalStateException("Agent 服务未运行，请返回首页启动后重试");
        var generation = RelayEgressGate.shared.generation();
        if (!generation.isCurrent()) throw new IllegalStateException("纯本地模式已开启，禁止发送云端心跳");
        var snapshot = active.commandConfiguration.snapshot();
        if (snapshot.scope() == null || !active.store.cloudEnabled())
            throw new IllegalStateException("云端未开启或尚未配对，请先检查云端配置");
        active.relay.postJSON(snapshot.registration(), "/v1/devices/register",
                RelayRegistrationPayload.forRelay(snapshot.registration()), 15_000, generation);
        if (!generation.isCurrent() || !active.commandConfiguration.isCurrent(snapshot))
            throw new IllegalStateException("连接配置已变更，请重新发送");
        active.sendHeartbeat(snapshot, generation);
        if (!generation.isCurrent() || !active.commandConfiguration.isCurrent(snapshot))
            throw new IllegalStateException("连接配置已变更，请重新自检");
        BridgeLog.info("standalone_manual_heartbeat_accepted");
    }

    static void enqueueCallEvent(Context context, String json) {
        if (!CALL_EVENTS.add(json)) return;
        start(context);
        StandaloneAgentService active = instance;
        if (active != null) active.eventWorker.execute(active::flushCallEvents);
    }

    @Override public void onCreate() {
        super.onCreate();
        // Android starts the FGS promotion deadline when startForegroundService() returns.
        // Promote before any preference, disk, or Shizuku initialization can delay onCreate().
        startForeground(BridgeNotification.WATCHDOG_ID,
                BridgeNotification.startup(this, "内置 Agent 正在启动"),
                ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING);
        store = new StandaloneAgentStore(this);
        relay = new StandaloneRelayClient();
        commandConfiguration = new RelayCommandConfiguration<>(store::registration, this::commandScope, commandRetry);
        standby = new RelayStandbyMonitor(this, this::signal);
        running = true;
        instance = this;
        START_GATE.created(this);
        getSharedPreferences("standalone_agent", MODE_PRIVATE).registerOnSharedPreferenceChangeListener(commandPreferences);
        ShizukuBridgeManager.get(this).ensureStarted();
        SimSlotJson.startSignals(this);
        SIMSlotObserver.start(this, () -> {
            SimSlotJson.startSignals(this);
            StandaloneAgentGateway.get(this).simSlotsChanged();
        });
        VoWLANGatewayService.start(this);
        standby.start();
        heartbeatWorker.scheduleWithFixedDelay(() -> heartbeatCycle(RelayStandbyMonitor.Event.TICK),
                0, 2, java.util.concurrent.TimeUnit.SECONDS);
        worker.execute(this::loop);
        worker.execute(this::commandLoop);
        worker.execute(this::smsLoop);
        BridgeLog.info("standalone_agent_created");
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) { return START_STICKY; }
    @Override public IBinder onBind(Intent intent) { return null; }

    /**
     * {@code adb shell dumpsys activity service <this component> [simulate-unauthorized]} prints the
     * Relay re-registration state; the optional argument feeds one simulated Relay 401 for on-device
     * verification. Callers need the DUMP permission, so only adb/shell can reach it.
     */
    @Override protected void dump(FileDescriptor fd, PrintWriter writer, String[] args) {
        long now = android.os.SystemClock.elapsedRealtime();
        if (args != null && Arrays.asList(args).contains("simulate-unauthorized")) {
            registrationRecovery.onFailure(new RelayHTTPException(401, "simulated by dumpsys"), now);
        }
        writer.println("relay_recovery " + registrationRecovery.describe(now));
        if (args != null && Arrays.asList(args).contains("sms-preflight")) {
            writer.println("sms_preflight " + ShizukuBridgeManager.get(this).smsPreflight());
        }
        if (args != null && Arrays.asList(args).contains("sim-mapping")) {
            // Read-only diagnostics: never expose account keys, ICCIDs, numbers or messages.
            writer.println("sim_mapping caller=" + android.os.Binder.getCallingUid()
                    + " self=" + android.os.Process.myUid());
            long diagnosticIdentity = android.os.Binder.clearCallingIdentity();
            try {
                var slots = DefaultCallAccount.snapshot(this);
                writer.println("sim_mapping count=" + slots.accounts().size() + " readable=" + slots.error().isEmpty());
                for (int index = 0; index < slots.accounts().size(); index++) {
                    var account = slots.accounts().get(index);
                    writer.println("sim_mapping index=" + index + " slot=" + account.slotIndex()
                            + " subscription=" + account.subscriptionId());
                    if (android.os.Build.VERSION.SDK_INT >= 30) {
                        try {
                            var telephony = getSystemService(android.telephony.TelephonyManager.class);
                            writer.println("sim_mapping direct_subscription="
                                    + (telephony == null ? -1 : telephony.getSubscriptionId(account.handle())));
                        } catch (RuntimeException error) {
                            writer.println("sim_mapping direct_error=" + error.getClass().getSimpleName());
                            String reason = String.valueOf(error.getMessage());
                            writer.println("sim_mapping privileged_required=" + reason.contains("READ_PRIVILEGED_PHONE_STATE")
                                    + " phone_state_required=" + reason.contains("READ_PHONE_STATE")
                                    + " attribution_mismatch=" + (reason.contains("does not belong") || reason.contains("callingPackage")));

                        }
                    }
                }
            } finally { android.os.Binder.restoreCallingIdentity(diagnosticIdentity); }
        }
    }

    /** Explicit, non-exported alarm. Never start or enable a disabled Agent. */
    public static final class HeartbeatAlarm extends android.content.BroadcastReceiver {
        @Override public void onReceive(Context context, Intent intent) {
            StandaloneAgentService active = instance;
            if (active != null && active.running) active.signal(RelayStandbyMonitor.Event.ALARM);
        }
    }

    private static long elapsed() { return android.os.SystemClock.elapsedRealtime(); }

    private void signal(RelayStandbyMonitor.Event event) {
        if (!running || standby == null) return;
        // Keep the CPU awake across the handoff from the alarm receiver to the
        // service thread. A queued job by itself does not prevent CPU suspend.
        RelayPowerLease handoff = needsHandoff(event) ? RelayPower.sync(this) : null;
        if (handoff != null) handoff.ensure(elapsed());
        try {
            heartbeatWorker.execute(() -> {
                try { heartbeatCycle(event); }
                finally { if (handoff != null) handoff.close(); }
            });
        } catch (java.util.concurrent.RejectedExecutionException stopped) {
            if (handoff != null) handoff.close();
        }
    }

    private static boolean needsHandoff(RelayStandbyMonitor.Event event) {
        return event == RelayStandbyMonitor.Event.ALARM || event == RelayStandbyMonitor.Event.PROBE;
    }

    // Subscribe before screen-off. Some OEMs freeze the process before its
    // SCREEN_OFF receiver runs. Only self-hosted peers negotiate this feature.
    private void setStandbyProbe(StandaloneWebSocket socket,
                                 RelayCommandConfiguration.Snapshot<JSONObject> snapshot) throws Exception {
        if (socket == null || socket != commandSocket || !StandaloneAgentStore.isPrivate(snapshot.registration())
                || !commandConfiguration.isCurrent(snapshot) || !commandRetry.currentTransport(snapshot.epoch(), commandTransport))
            return;
        socket.writeText("{\"event\":\"standby_v1\",\"enabled\":true}");
    }

    private void heartbeatCycle(RelayStandbyMonitor.Event event) {
        if (!running) return;
        try {
            var generation = RelayEgressGate.shared.generation();
            var snapshot = commandConfiguration.snapshot();
            long epoch = snapshot.epoch();
            if (snapshot.scope() == null || !generation.isCurrent() || !running) {
                standby.schedule(-1);
                return;
            }
            boolean sleeping = standby.screenOff();
            heartbeatSchedule.screenOff(sleeping);
            long now = elapsed();
            if (event == RelayStandbyMonitor.Event.PROBE) heartbeatSchedule.probe(epoch, now);
            boolean handover = event == RelayStandbyMonitor.Event.HANDOVER;
            boolean restored = event == RelayStandbyMonitor.Event.RESTORED;
            boolean resume = event == RelayStandbyMonitor.Event.RESUME;
            var link = commandHealth(epoch, now, sleeping && !restored && !resume);
            boolean reconnect = commandRetry.shouldRecover(epoch, now, link, restored || resume, handover);
            if (reconnect) {
                commandChannelConnected = false;
                commandRetry.networkChanged(epoch, now);
                commandWake.release();
                if (handover) StandaloneCloudMediaManager.networkChanged();
                BridgeLog.info("standalone_command_reconnect cause=" + event.name());
            }
            if (reconnect || restored || (resume && heartbeatSchedule.due(epoch, now))) {
                heartbeatSchedule.recover(epoch, now);
            }
            // Registration is serialized by loop(). Once it succeeds the independent
            // timer is not queued behind SMS scans, command polling or call events.
            if (registeredEpoch != epoch) {
                standby.schedule(-1);
                return;
            }
            if (heartbeatSchedule.due(epoch, now)) {
                if (!commandConfiguration.isCurrent(snapshot) || !generation.isCurrent()) return;
                try (RelayPowerLease lease = RelayPower.sync(this)) {
                    if (sleeping && !needsHandoff(event)) lease.ensure(now);
                    sendHeartbeat(snapshot, generation);
                    registrationRecovery.onAuthenticated();
                    BridgeLog.info("standalone_heartbeat_accepted screen_off=" + sleeping
                            + " trigger=" + event.name() + " control=" + commandFresh(elapsed()));
                } catch (Exception heartbeatError) {
                    if (!commandConfiguration.isCurrent(snapshot)) return;
                    registrationRecovery.onFailure(heartbeatError, elapsed());
                    BridgeLog.error("standalone_heartbeat_failed", heartbeatError);
                }
            }
            standby.schedule(sleeping && generation.isCurrent() && commandConfiguration.isCurrent(snapshot)
                    ? heartbeatSchedule.deadline(epoch) : -1);
        } catch (RuntimeException error) {
            // An uncaught error cancels all future fixed-delay executions.
            BridgeLog.error("standalone_heartbeat_cycle_failed", error);
        }
    }

    private RelayCommandRetryState.Link commandHealth(long epoch, long now, boolean sleeping) {
        boolean attached = commandChannelConnected && commandSocket != null && epoch == commandEpoch
                && commandRetry.currentTransport(epoch, commandTransport);
        return RelayCommandRetryState.health(attached, now, commandProofAt, privateCommand && sleeping);
    }

    private boolean commandFresh(long now) {
        RelayStandbyMonitor monitor = standby;
        return commandHealth(commandEpoch, now, monitor != null && monitor.screenOff())
                == RelayCommandRetryState.Link.FRESH;
    }

    private String relayDetail() {
        boolean seen = commandFresh(elapsed());
        long heartbeat = store.lastHeartbeat();
        long age = System.currentTimeMillis() - heartbeat;
        String beat = heartbeat == 0 || age < 0 ? "等待心跳" :
                age > RelayPathStatus.ONLINE_MS ? "心跳超时" : "心跳正常";
        return beat + (seen ? " · 控制已连接" : " · 控制重连中");
    }

    static void describeChannels(JSONObject status) throws Exception {
        var service = instance;
        if (!status.optBoolean("cloud_enabled") || service == null || !service.running) return;
        var snapshot = service.commandConfiguration.snapshot();
        if (snapshot.scope() == null || snapshot.epoch() != service.registeredEpoch) return;
        long gap = service.heartbeatSchedule.lastStandbyGap(snapshot.epoch());
        if (gap >= 0) status.put("standby_gap_ms", gap);
        status.put("command_connected", service.commandFresh(elapsed()))
                .put("media_state", StandaloneCloudMediaManager.mediaState());
    }

    private void loop() {
        int failures = 0;
        while (running) {
            try {
                SMSInboxScanner.scanIfDue(this);
                var snapshot = commandConfiguration.snapshot();
                JSONObject registration = snapshot.registration();
                if (registration == null || snapshot.scope() == null || !store.cloudEnabled()) {
                    update(registration == null ? "内置 Agent 在线 · 等待 iPhone 配对" : "内置 Agent 在线 · 云端已关闭");
                    Thread.sleep(2_000);
                    continue;
                }
                syncRegistration(registration);
                if (!commandConfiguration.isCurrent(snapshot)) continue;
                long now = System.currentTimeMillis();
                if (registeredEpoch != snapshot.epoch()) {
                    registeredEpoch = snapshot.epoch();
                    signal(RelayStandbyMonitor.Event.TICK);
                }
                flushCallEvents();
                if (commandConfiguration.isCurrent(snapshot) && CommandPollingPolicy.shouldPoll(commandFresh(elapsed()), lastCommandPoll, now,
                        commandRetry.remainingMillis(android.os.SystemClock.elapsedRealtime()))) {
                    lastCommandPoll = now;
                    long network = commandRetry.networkVersion();
                    try { pollCommands(snapshot); }
                    catch (Exception error) { if (commandConfiguration.isCurrent(snapshot)) commandFailure(snapshot.epoch(), network, -1, error); }
                }
                failures = 0;
                update(relayDetail());
                Thread.sleep(2_000);
            } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
                return;
            } catch (Exception error) {
                failures++;
                registrationRecovery.onFailure(error, android.os.SystemClock.elapsedRealtime());
                store.recordError(error.getClass().getSimpleName() + ": " + error.getMessage());
                BridgeLog.error("standalone_agent_cycle_failed failures=" + failures, error);
                update("内置 Agent 正在重连 · " + failures);
                try { Thread.sleep(RelayRetryPolicy.delayMillis(failures, error)); }
                catch (InterruptedException interrupted) { Thread.currentThread().interrupt(); return; }
            }
        }
    }

    private void syncRegistration(JSONObject registration) throws Exception {
        JSONObject payload = RelayRegistrationPayload.forRelay(registration);
        int hash = RelayRegistrationPayload.syncKey(registration).hashCode();
        // A Relay 401 means the device record is gone; re-post the unchanged registration. The
        // signal is one-shot, so a failed re-post waits for the next back-off window instead of
        // retrying every cycle.
        if (registrationRecovery.takeResync(android.os.SystemClock.elapsedRealtime())) {
            BridgeLog.info("standalone_relay_reregister reason=unauthorized");
        } else if (hash == syncedRegistrationHash) {
            return;
        }
        try (var power = RelayPower.sync(this)) {
            if (standby.screenOff()) power.ensure(elapsed());
            relay.postJSON(registration, "/v1/devices/register", payload, 15_000);
        }
        syncedRegistrationHash = hash;
        store.recordSuccess();
        BridgeLog.info("standalone_relay_registration_synced");
    }

    private synchronized void sendHeartbeat(RelayCommandConfiguration.Snapshot<JSONObject> snapshot,
                               RelayEgressGate.Generation generation) throws Exception {
        if (!generation.isCurrent() || !commandConfiguration.isCurrent(snapshot))
            throw new IllegalStateException("连接配置已变更，请重新自检");
        try {
            postHeartbeat(snapshot.registration(), generation);
        } catch (Exception error) {
            heartbeatSchedule.failed(snapshot.epoch(), android.os.SystemClock.elapsedRealtime(),
                    error, StandaloneAgentStore.isPrivate(snapshot.registration()));
            throw error;
        }
        if (!generation.isCurrent() || !commandConfiguration.isCurrent(snapshot))
            throw new IllegalStateException("连接配置已变更，请重新自检");
        heartbeatSchedule.succeeded(snapshot.epoch(), android.os.SystemClock.elapsedRealtime());
        store.recordHeartbeat(snapshot.registration());
    }

    private void postHeartbeat(JSONObject registration, RelayEgressGate.Generation generation) throws Exception {
        JSONObject heartbeat = identity(registration)
                .put("battery", AndroidBatteryStatus.snapshot(this))
                .put("event", "agent_heartbeat").put("agent_version", "standalone-0.1.0")
                .put("agent_id", registration.optString("android_agent_id", AndroidAgentIdentity.agentID(this)))
                .put("agent_kind", "standalone")
                .put("command_routing_version", 1)
                .put("device_name", AndroidAgentIdentity.deviceName())
                .put("manufacturer", registration.optString("android_manufacturer", android.os.Build.MANUFACTURER))
                .put("model", registration.optString("android_model", android.os.Build.MODEL))
                .put("phone_number", AndroidAgentIdentity.phoneNumber(this))
                .put("sim_slots", SimSlotJson.slots(this))
                .put("at_ok", true).put("cellular_state", "registered")
                .put("cellular_registration", "Android Telecom")
                .put("cellular_recovery", "not_required").put("ecm_carrier", "android-default");
        relay.postJSON(registration, "/v1/events/heartbeat", heartbeat, 12_000, generation);
    }

    private void pollCommands(RelayCommandConfiguration.Snapshot<JSONObject> snapshot) throws Exception {
        var generation = RelayEgressGate.shared.generation();
        if (!generation.isCurrent()) return;
        if (!commandConfiguration.isCurrent(snapshot)) return;
        JSONObject registration = snapshot.registration();
        JSONObject batch = relay.postJSON(registration, "/v2/commands/pull", identity(registration), 12_000);
        JSONArray commands = batch.optJSONArray("commands");
        if (commands == null) return;
        for (int index = 0; index < commands.length(); index++) {
            if (!generation.isCurrent()) return;
            if (!commandConfiguration.isCurrent(snapshot)) return;
            JSONObject command = commands.getJSONObject(index);
            if (!agentID(registration).equals(command.optString("target_agent_id"))) continue;
            String commandID = command.optString("command_id", "").toLowerCase();
            if (commandID.isBlank() || completedCommands.contains(commandID)) continue;
            JSONObject result;
            try {
                String expires = command.optString("expires_at", "");
                if (expires.isEmpty() || Instant.now().isAfter(Instant.parse(expires))) {
                    result = new JSONObject().put("command_id", commandID).put("status", "failed")
                            .put("error", "云端命令已过期");
                } else {
                    if (!commandConfiguration.isCurrent(snapshot)) return;
                    result = StandaloneAgentGateway.get(this).executeCloudCommand(command,
                            () -> generation.isCurrent() && commandConfiguration.isCurrent(snapshot));
                }
            } catch (Exception error) {
                result = new JSONObject().put("command_id", commandID).put("status", "failed")
                        .put("error", DebugRedactor.sanitize(error.getMessage()));
            }
            JSONObject completion = identity(registration);
            for (String key : new String[]{"command_id", "status", "result", "error"}) {
                if (result.has(key)) completion.put(key, result.get(key));
            }
            if (!commandConfiguration.isCurrent(snapshot)) return;
            if (!generation.isCurrent()) return;
            relay.postJSON(registration, "/v2/commands/complete", completion, 12_000);
            rememberCompleted(commandID);
        }
    }

    private void commandLoop() {
        while (running) {
            var generation = RelayEgressGate.shared.generation();
            StandaloneWebSocket socket = null;
            long connectedAt = -1;
            long network = commandRetry.networkVersion();
            long epoch = -1;
            RelayCommandConfiguration.Snapshot<JSONObject> snapshot = null;
            try {
                snapshot = commandConfiguration.snapshot();
                JSONObject registration = snapshot.registration();
                epoch = snapshot.epoch();
                if (registration == null || !store.cloudEnabled()) {
                    Thread.sleep(2_000);
                    continue;
                }
                if (!commandRetry.isCurrent(epoch)) { Thread.sleep(2_000); continue; }
                long cooldown = commandRetry.remainingMillis(android.os.SystemClock.elapsedRealtime());
                if (cooldown > 0) {
                    commandWake.tryAcquire(Math.min(2_000, cooldown), java.util.concurrent.TimeUnit.MILLISECONDS);
                    continue;
                }
                commandWake.drainPermits();
                URI relayURI = URI.create(registration.getString("relay_url"));
                String deviceID = URLEncoder.encode(registration.getString("device_id"), "UTF-8")
                        .replace("+", "%20");
                URI endpoint = URI.create("wss://" + relayURI.getRawAuthority()
                        + "/v2/devices/" + deviceID + "/commands/connect?agent_id="
                        + URLEncoder.encode(agentID(registration), "UTF-8").replace("+", "%20"));
                final long connectionEpoch = epoch;
                try (var power = RelayPower.sync(this)) {
                    if (standby.screenOff()) power.ensure(elapsed());
                    socket = StandaloneWebSocket.connect(endpoint, registration.getString("device_secret"),
                            attempt -> commandRetry.attach(connectionEpoch, network, attempt),
                            () -> (javax.net.ssl.SSLSocket)javax.net.ssl.SSLSocketFactory.getDefault().createSocket());
                }
                if (!running || !commandRetry.attach(epoch, network, socket)) continue;
                commandSocket = socket;
                commandEpoch = epoch;
                commandTransport = network;
                privateCommand = StandaloneAgentStore.isPrivate(registration);
                commandProofAt = connectedAt = elapsed();
                socket.onInbound(() -> commandProofAt = elapsed());
                commandChannelConnected = true;
                socket.setReadTimeout(20_000);
                setStandbyProbe(socket, snapshot);
                BridgeLog.info("standalone_command_channel_connected");
                final var commandSnapshot = snapshot;
                while (running && generation.isCurrent() && commandRetry.currentTransport(epoch, network)
                        && commandConfiguration.isCurrent(snapshot)) {
                    try {
                        StandaloneWebSocket.Message message = socket.read();
                        if (message.opcode() != 1) continue;
                        JSONObject command = new JSONObject(new String(message.payload(), StandardCharsets.UTF_8));
                        if (!commandConfiguration.isCurrent(snapshot) || !commandRetry.currentTransport(epoch, network)) break;
                        if (!generation.isCurrent()) break;
                        if (StandaloneAgentStore.isPrivate(registration)
                                && "heartbeat_probe_v1".equals(command.optString("event")) && !command.has("command_id")) {
                            if (standby.screenOff()) signal(RelayStandbyMonitor.Event.PROBE);
                            setStandbyProbe(socket, snapshot);
                            continue;
                        }
                        if (!agentID(registration).equals(command.optString("target_agent_id"))) continue;
                        JSONObject result = StandaloneAgentGateway.get(this).executeCloudCommand(command,
                                () -> generation.isCurrent() && commandConfiguration.isCurrent(commandSnapshot)
                                        && commandRetry.currentTransport(connectionEpoch, network));
                        socket.writeText(result.toString());
                    } catch (SocketTimeoutException timeout) {
                        if (!commandFresh(elapsed())) throw new SocketTimeoutException("command peer timeout");
                        socket.writePing("command-keepalive".getBytes(StandardCharsets.US_ASCII));
                    }
                }
            } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
                return;
            } catch (Exception error) {
                if (running && commandConfiguration.isCurrent(snapshot)) commandFailure(epoch, network, connectedAt, error);
            } finally {
                commandChannelConnected = false;
                commandSocket = null;
                if (socket != null) socket.close();
            }
        }
    }

    private String commandScope(JSONObject registration) {
        String scope = null;
        if (!RelayEgressGate.shared.isBlocked() && running && registration != null && !registration.optBoolean("local_mode",false)
                && registration.optBoolean("cloud_enabled",true)) {
            String id = agentID(registration);
            if (RelayCommandRetryState.validAgentID(id)) {
                // Only transport identity participates: SIM, metadata and push-token refreshes do not reconnect.
                scope = new JSONArray().put(registration.optString("relay_url"))
                        .put(registration.optString("device_id")).put(registration.optString("device_secret"))
                        .put(id).toString();
            }
        }
        return scope;
    }

    private static String agentID(JSONObject registration) { return registration.optString("android_agent_id", ""); }

    private void commandFailure(long epoch, long network, long connectedAt, Throwable error) {
        long now = elapsed();
        RetryDecision decision = commandRetry.failedFor(epoch, network, now, connectedAt < 0 ? 0 : Math.max(0, now - connectedAt),
                error, java.util.concurrent.ThreadLocalRandom.current().nextDouble());
        if (decision == null) return;
        registrationRecovery.onFailure(error, now);
        BridgeLog.info("standalone_command_retry reason=" + decision.reason() + " tier=" + decision.failures()
                + " delay_ms=" + decision.delayMillis() + " fallback=false");
    }

    private void flushCallEvents() {
        var generation = RelayEgressGate.shared.generation();
        if (store == null || !store.cloudEnabled()) return;
        JSONObject registration = store.registration();
        if (registration == null) return;
        synchronized (callEventLock) {
            for (int attempt = 0; attempt < 3; attempt++) {
                if (!generation.isCurrent()) return;
                String encoded = CALL_EVENTS.peek();
                if (encoded == null) return;
                try {
                    StandaloneCloudMediaManager.get(this).handleCallEvent(
                            registration, new JSONObject(encoded), relay);
                    if (!generation.isCurrent()) return;
                    CALL_EVENTS.poll();
                } catch (Exception error) {
                    if (!generation.isCurrent()) return;
                    if (callEventRetry.shouldDrop(encoded, error, android.os.SystemClock.elapsedRealtime())) {
                        // A refused or long-failing event must not hold every later event,
                        // including the "ended" that closes the cloud call, behind it.
                        CALL_EVENTS.poll();
                        BridgeLog.info("standalone_call_event_dropped " + CloudCallRetryPolicy.describe(error));
                        try {
                            StandaloneCloudMediaManager.get(this).abandonCallEvent(encoded);
                        } catch (RuntimeException abandonError) {
                            // The event is already out of the queue; escaping here would end the
                            // single event-worker thread and crash the process.
                            BridgeLog.error("standalone_call_event_drop_failed", abandonError);
                        }
                        continue;
                    }
                    BridgeLog.info("standalone_call_event_retry failures=" + (attempt + 1)
                            + " " + CloudCallRetryPolicy.describe(error));
                    try { Thread.sleep(500); } catch (InterruptedException interrupted) {
                        Thread.currentThread().interrupt();
                        return;
                    }
                    if (attempt == 2) return;
                }
            }
        }
    }

    static CloudSMSStatus.Summary smsSummary() {
        var active = instance;
        var status = active == null || !active.running ? null : active.smsStatus;
        return status == null ? CloudSMSStatus.Summary.EMPTY : status.summary();
    }

    private synchronized SMSSnapshot smsSnapshot() {
        var generation = RelayEgressGate.shared.generation();
        var snapshot = commandConfiguration.snapshot();
        long epoch = smsTransport.configure(snapshot.scope() == null ? null : Long.toString(snapshot.epoch()));
        smsStatus = snapshot.scope() == null ? null : CloudSMSStatus.forConnection(smsStatus, epoch, generation);
        return new SMSSnapshot(snapshot, epoch, generation, smsStatus);
    }

    private void smsLoop() {
        while (running) {
            try {
                var snapshot = smsSnapshot();
                if (snapshot.generation().isCurrent() && snapshot.configuration().scope() != null) flushEvents(snapshot);
            } catch (Exception error) {
                BridgeLog.info("standalone_sms_cycle_failed type=" + error.getClass().getSimpleName());
            }
            try { Thread.sleep(2_000); }
            catch (InterruptedException stopped) { Thread.currentThread().interrupt(); return; }
        }
    }

    private void flushEvents(SMSSnapshot snapshot) throws Exception {
        JSONObject registration = snapshot.configuration().registration();
        var generation = snapshot.generation();
        StandaloneSMSStore smsStore = new StandaloneSMSStore(this);
        JSONArray smsPending = smsStore.cloudPending(registration.getString("device_id"), System.currentTimeMillis());
        Map<String, JSONObject> events = new LinkedHashMap<>();
        // With an E2E key for this registration every SMS goes up sealed (issue #24), never in plaintext.
        byte[] e2eKey = E2EKeyStore.forRegistration(this, registration);
        boolean privateInbox = StandaloneAgentStore.isPrivate(registration);
        if (privateInbox && e2eKey == null)
            throw new IllegalStateException("自建中继短信密钥缺失，请在本地重新同步");
        E2ESMSCrypto.Keys keys = e2eKey == null ? null : E2ESMSCrypto.keys(e2eKey);
        for (int index = 0; index < smsPending.length(); index++) {
            if (!generation.isCurrent()) return;
            JSONObject source = smsPending.getJSONObject(index);
            String timestamp = CloudSMSUploader.uploadTimestamp(source.optString("timestamp", ""), System.currentTimeMillis());
            events.put(source.getString("delivery_id"), CloudSMSEvent.body(identity(registration), source, timestamp, keys, privateInbox));
        }
        // One SMS the Relay refuses or cannot push must neither stall the others nor fail the agent cycle.
        CloudSMSStatus status = snapshot.status();
        smsUploader.flush(new ArrayList<>(events.keySet()),
                status.observe(events.keySet(), id -> relay.post(registration, "/v1/events/sms", events.get(id), 12_000,
                        generation, smsTransport, snapshot.epoch())),
                new CloudSMSUploader.Ledger() {
                    public void settled(String id) throws Exception {
                        if (generation.isCurrent() && commandConfiguration.isCurrent(snapshot.configuration()) && smsTransport.isCurrent(snapshot.epoch())) {
                            smsStore.markCloudSent(id);
                            var result = status.settled(id);
                            BridgeLog.debug("standalone_sms_upload_settled result=" + result);
                        }
                    }
                    public void rejected(String id) throws Exception {
                        if (generation.isCurrent() && commandConfiguration.isCurrent(snapshot.configuration()) && smsTransport.isCurrent(snapshot.epoch())) {
                            smsStore.markCloudRejected(id);
                            status.rejected(id);
                        }
                    }
                }, (error, verdict, attempt, pause) -> smsFailure(status, error, verdict, attempt, pause),
                android.os.SystemClock::elapsedRealtime,
                () -> running && generation.isCurrent() && commandConfiguration.isCurrent(snapshot.configuration())
                        && smsTransport.isCurrent(snapshot.epoch()), keys != null);
    }

    private void smsFailure(CloudSMSStatus status, Throwable smsError, CloudSMSUploader.Verdict verdict,
                            int attempt, long pauseMillis) {
        registrationRecovery.onFailure(smsError, android.os.SystemClock.elapsedRealtime());
        String detail = smsError instanceof RelayHTTPException http ? " status=" + http.statusCode() : "";
        if (verdict == CloudSMSUploader.Verdict.DROP) {
            BridgeLog.info("standalone_sms_upload_dropped attempt=" + attempt + detail);
        } else {
            var result = status.retrying(smsError);
            BridgeLog.info("standalone_sms_upload_retry verdict=" + verdict.name().toLowerCase(java.util.Locale.ROOT)
                    + " attempt=" + attempt + " pause_ms=" + pauseMillis + " result=" + result + detail);
        }
    }

    private static JSONObject identity(JSONObject registration) throws Exception {
        return new JSONObject().put("device_id", registration.getString("device_id"))
                .put("agent_id", agentID(registration))
                .put("device_secret", registration.getString("device_secret"));
    }

    private void rememberCompleted(String commandID) {
        completedCommands.add(commandID);
        while (completedCommands.size() > 128) {
            completedCommands.remove(completedCommands.iterator().next());
        }
    }

    private void update(String detail) {
        long now = System.currentTimeMillis();
        if (!notificationGate.shouldPublish(detail, now)) return;
        getSystemService(android.app.NotificationManager.class).notify(
                BridgeNotification.WATCHDOG_ID, BridgeNotification.status(this, detail));
        notificationGate.published(detail, now);
    }

    @Override public void onDestroy() {
        running = false;
        if (instance == this) instance = null;
        START_GATE.destroyed(this);
        if (standby != null) standby.close();
        heartbeatWorker.shutdownNow();
        eventWorker.shutdownNow();
        getSharedPreferences("standalone_agent", MODE_PRIVATE).unregisterOnSharedPreferenceChangeListener(commandPreferences);
        commandConfiguration.stop();
        smsTransport.configure(null);
        StandaloneWebSocket socket = commandSocket;
        if (socket != null) socket.close();
        worker.shutdownNow();
        SIMSlotObserver.stop(this);
        SimSlotJson.stopSignals();
        StandaloneCloudMediaManager.get(this).close();
        BridgeLog.info("standalone_agent_destroyed");
        super.onDestroy();
    }
}
