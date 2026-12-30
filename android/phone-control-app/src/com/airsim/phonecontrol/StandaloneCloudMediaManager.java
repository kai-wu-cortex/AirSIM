package com.airsim.phonecontrol;

import org.json.JSONObject;

import java.io.Closeable;
import java.io.DataInputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.net.URI;
import java.net.URLEncoder;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.time.Instant;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicLong;

/** Owns the single cloud call and bridges Relay WebSocket media to loopback Shizuku PCM. */
final class StandaloneCloudMediaManager implements Closeable {
    private static volatile StandaloneCloudMediaManager instance;

    static StandaloneCloudMediaManager get(android.content.Context context) {
        StandaloneCloudMediaManager value = instance;
        if (value == null) {
            synchronized (StandaloneCloudMediaManager.class) {
                value = instance;
                if (value == null) instance = value = new StandaloneCloudMediaManager(context);
            }
        }
        return value;
    }

    private final android.content.Context context;
    private final ExecutorService sessions = Executors.newCachedThreadPool();
    private final Object lock = new Object();
    private CloudSession active;
    private final CloudCallRetryPolicy.IncomingIdentities<Descriptor> incomingIdentities =
            new CloudCallRetryPolicy.IncomingIdentities<>();

    private static CloudSession currentSession() {
        var manager = instance;
        if (manager == null) return null;
        synchronized (manager.lock) { return manager.active; }
    }

    static void networkChanged() {
        CloudSession session = currentSession();
        // Only drop the old transport. The same call identity and retry budget survive.
        if (session != null && session.running) closeSocket(session.webSocket);
    }

    static String mediaState() {
        CloudSession session = currentSession();
        if (session == null || !session.running || !session.relayGeneration.isCurrent()) return "idle";
        if (session.webSocket == null) return "connecting";
        if (!session.mediaStarted) return "waiting";
        UplinkCounters counters = session.ingress;
        long now = android.os.SystemClock.elapsedRealtime();
        boolean up = counters.lastUp >= 0 && now - counters.lastUp < 3_000;
        boolean down = counters.lastDown >= 0 && now - counters.lastDown < 3_000;
        return up && down ? "duplex" : up ? "uplink" : down ? "downlink" : "preparing";
    }

    private static String incomingKey(JSONObject registration, String androidID) {
        return registration.optString("relay_url") + "\n" + registration.optString("device_id") + "\n" + androidID;
    }

    private StandaloneCloudMediaManager(android.content.Context context) {
        this.context = context.getApplicationContext();
    }

    void startOutgoing(JSONObject call, CallRepository.OutgoingCallObservation observation) {
        var generation = RelayEgressGate.shared.generation();
        boolean started = false;
        try {
            if (call == null || !generation.isCurrent()) return;
            Descriptor descriptor = Descriptor.from(call);
            descriptor.outgoingObservation = observation;
            bindOutgoing(descriptor);
            start(descriptor, generation);
            started = true;
        }
        catch (Exception error) { BridgeLog.error("standalone_outgoing_media_invalid", error); }
        finally { if (!started && observation != null) observation.close(); }
    }

    private void bindOutgoing(Descriptor descriptor) {
        synchronized (descriptor) {
            if (!descriptor.androidID.isEmpty() || !"outgoing".equals(descriptor.direction)
                    || descriptor.outgoingObservation == null) return;
            // Creation is observed before dialing and survives Telecom removal. A delayed
            // terminal event can still clean up its own call, never an arbitrary old event.
            String candidate = descriptor.outgoingObservation.matchingCallID();
            if (!candidate.isEmpty()) {
                descriptor.androidID = candidate;
                descriptor.outgoingObservation.close();
                descriptor.outgoingObservation = null;
            }
        }
    }

    String androidCallIDFor(JSONObject call) {
        if (call == null) return "";
        synchronized (lock) {
            // Publish identity before waiting for HTTP: APNs can arrive even if its
            // HTTP acknowledgement is lost, and LAN answer must resolve that UUID.
            java.util.List<Descriptor> candidates = incomingIdentities.values();
            if (active != null) candidates.add(active.descriptor);
            for (Descriptor descriptor : candidates) {
                bindOutgoing(descriptor);
                String resolved = new CloudCallTarget(descriptor.callID, descriptor.callUUID,
                        descriptor.generation, descriptor.androidID).resolve(
                        call.optString("call_id"), call.optString("call_uuid"), call.optLong("generation", 1));
                if (!resolved.isEmpty() && CallRepository.state(resolved) >= 0) return resolved;
            }
            return "";
        }
    }

    record AnswerTarget(String androidID, boolean outgoing, int state, boolean waitingForTelecom) {}

    /** Resolve direction from our owned descriptor, never from an untrusted control frame. */
    AnswerTarget cloudAnswerTarget(JSONObject call) {
        if (call == null) return null;
        synchronized (lock) {
            var candidates = incomingIdentities.values();
            if (active != null && active.running && active.relayGeneration.isCurrent()) candidates.add(active.descriptor);
            for (Descriptor descriptor : candidates) {
                if (!descriptor.callID.equals(call.optString("call_id"))
                        || !descriptor.callUUID.equalsIgnoreCase(call.optString("call_uuid"))
                        || descriptor.generation != call.optLong("generation", -1)) continue;
                bindOutgoing(descriptor);
                boolean outgoing = "outgoing".equals(descriptor.direction);
                return new AnswerTarget(descriptor.androidID, outgoing, CallRepository.state(descriptor.androidID),
                        outgoing && descriptor.androidID.isEmpty() && descriptor.outgoingObservation != null);
            }
            return null;
        }
    }

    void handleCallEvent(JSONObject registration, JSONObject event, StandaloneRelayClient relay) throws Exception {
        var generation = RelayEgressGate.shared.generation();
        if (!generation.isCurrent()) return;
        String state = event.optString("state", "");
        String direction = event.optString("direction", "");
        String androidID = event.optString("call_id", "");
        Descriptor descriptor;
        synchronized (lock) {
            descriptor = active == null ? null : active.descriptor;
        }
        if ("incoming".equals(direction) && "incoming".equals(state) && descriptor == null) {
            // A queued ringing event can survive a Relay time-out until after the
            // carrier call has ended. Never wake CallKit with a stale ring.
            if (CallRepository.state(androidID) != android.telecom.Call.STATE_RINGING) {
                BridgeLog.info("standalone_incoming_skipped_ended");
                return;
            }
            String identityKey = incomingKey(registration, androidID);
            boolean retry = incomingIdentities.get(identityKey) != null;
            descriptor = incomingIdentities.getOrCreate(identityKey, () -> Descriptor.incoming(registration, androidID));
            BridgeLog.info("standalone_incoming_identity call_id=" + DebugRedactor.safeIdentifier(androidID)
                    + " call_uuid=" + DebugRedactor.safeIdentifier(descriptor.callUUID) + " retry=" + retry);
            JSONObject payload = identity(registration).put("event", "incoming_call")
                    .put("call_id", descriptor.callID).put("call_uuid", descriptor.callUUID)
                    .put("generation", descriptor.generation).put("call_secret", descriptor.secret)
                    .put("number", event.optString("number", "")).put("caller_name", "")
                    .put("slot_index", event.optInt("slot_index", -1))
                    .put("issued_at", Instant.now().toString())
                    .put("expires_at", Instant.now().plusSeconds(90).toString())
                    .put("media_transport", "legacy_pcm");
            // Keep ringing latency bounded; a failed call event stays queued for
            // the priority retry path instead of blocking the agent loop for 15s.
            try (var announce = RelayPower.sync(context)) {
                announce.ensure(android.os.SystemClock.elapsedRealtime());
                postRelay(registration, relay, "/v2/events/call", payload, 5_000);
                // A call can end while HTTP is outstanding. Do not start media afterward.
                if (CallRepository.state(androidID) == android.telecom.Call.STATE_RINGING) start(descriptor, generation);
            }
        } else if (descriptor != null && descriptor.androidID.isEmpty()) {
            bindOutgoing(descriptor);
            synchronized (lock) {
                if (active != null && active.descriptor == descriptor) {
                    synchronized (active) {
                        if (active.running && active.mediaStarted && active.pcm != null && !active.pcm.isClosed()) {
                            if (!descriptor.androidID.isBlank()) {
                                RemoteAudioSessionRegistry.setCloud(active.pcm, true, descriptor.androidID);
                            }
                        }
                    }
                }
            }
        }
        if (descriptor == null) descriptor = incomingIdentities.get(incomingKey(registration, androidID));
        if (descriptor != null && !CloudCallTarget.owns(descriptor.androidID, androidID)) {
            // Call waiting, or a late event of an earlier call: it must not rewrite or end
            // the lifecycle of the call this session owns.
            BridgeLog.info("standalone_call_event_other_call state=" + state);
            return;
        }
        if (descriptor != null) {
            String phase = phase(state);
            if (!phase.isEmpty()) {
                // Carrier state must not wait behind slow HTTP or the PCM handshake.
                // Recheck the live owned Telecom call; a queued event alone is not proof.
                if ("active".equals(phase)) {
                    CloudSession session;
                    synchronized (lock) { session = active; }
                    if (session != null && session.descriptor == descriptor)
                        session.publishCarrierActive(session.webSocket, false);
                }
                JSONObject lifecycle = identity(registration).put("event", "call_state")
                        .put("call_id", descriptor.callID).put("call_uuid", descriptor.callUUID)
                        .put("generation", descriptor.generation).put("phase", phase)
                        .put("source", "agent").put("timestamp", Instant.now().toString())
                        .put("trace_id", "standalone-" + descriptor.callUUID + "-" + phase);
                postCallState(registration, relay, lifecycle);
                if ("active".equals(phase) || "ended".equals(phase)) {
                    JSONObject owner = identity(registration).put("event", "call_owner")
                            .put("call_id", descriptor.callID).put("call_uuid", descriptor.callUUID)
                            .put("generation", descriptor.generation).put("owner", "android")
                            .put("phase", phase)
                            .put("direction", direction)
                            .put("number", event.optString("number", ""))
                            .put("slot_index", event.optInt("slot_index", -1))
                            .put("timestamp", Instant.now().toString());
                    // Only an explicit native terminal fact can authorize a missed alert.
                    if ("ended".equals(phase) && event.has("missed"))
                        owner.put("missed", event.optBoolean("missed", false));
                    // Best effort: an older Relay may not know owner=android yet, and
                    // this notification must never block the authoritative call path.
                    try {
                        relay.postJSON(registration, "/v1/events/call-owner", owner, 12_000);
                    } catch (Exception error) {
                        BridgeLog.info("standalone_call_owner_push_failed type="
                                + error.getClass().getSimpleName());
                    }
                }
            }
            if ("ended".equals(state)) closeActive(descriptor);
        }
    }

    /**
     * A crash/uninstall can leave a ringing/active lifecycle in Relay forever. The
     * next real call is then rejected with 409 identity_mismatch and never reaches
     * PushKit. Close only the exact stale identity returned by Relay, then retry the
     * current lifecycle once.
     */
    private void postCallState(JSONObject registration, StandaloneRelayClient relay,
                               JSONObject lifecycle) throws Exception {
        postRelay(registration, relay, "/v2/events/call-state", lifecycle, 12_000);
    }

    private static long eventAgeMillis(JSONObject event) {
        String eventID = event.optString("event_id", "");
        int dash = eventID.indexOf('-');
        if (dash <= 0) return 0;
        try { return Math.max(0, System.currentTimeMillis() - Long.parseLong(eventID.substring(0, dash))); }
        catch (NumberFormatException ignored) { return 0; }
    }

    private void postRelay(JSONObject registration, StandaloneRelayClient relay, String path,
                           JSONObject payload, int timeoutMillis) throws Exception {
        try {
            relay.postJSON(registration, path, payload, timeoutMillis);
        } catch (RelayHTTPException error) {
            if (error.statusCode() != 409) throw error;
            JSONObject response;
            try { response = new JSONObject(error.detailBody()); }
            catch (Exception ignored) { throw error; }
            if (!"identity_mismatch".equals(response.optString("reason"))) throw error;
            JSONObject stale = response.optJSONObject("lifecycle");
            if (stale == null || stale.optString("call_id").isBlank()
                    || stale.optString("call_uuid").isBlank()) throw error;
            JSONObject ended = identity(registration)
                    .put("event", "call_state")
                    .put("call_id", stale.optString("call_id"))
                    .put("call_uuid", stale.optString("call_uuid"))
                    .put("generation", Math.max(1, stale.optLong("generation", 1)))
                    .put("phase", "ended")
                    .put("source", "agent")
                    .put("timestamp", Instant.now().toString())
                    .put("trace_id", "standalone-stale-" + stale.optString("call_uuid"));
            relay.postJSON(registration, "/v2/events/call-state", ended, 12_000);
            BridgeLog.info("standalone_cloud_stale_call_cleared");
            relay.postJSON(registration, path, payload, timeoutMillis);
        }
    }

    private void start(Descriptor descriptor, RelayEgressGate.Generation generation) {
        synchronized (lock) {
            if (!generation.isCurrent()) return;
            if (active != null && active.descriptor.same(descriptor)) return;
            if (active != null) active.close();
            active = new CloudSession(descriptor, generation);
            sessions.execute(active);
        }
    }

    /**
     * The Relay will never take this queued call event. When it was the carrier's "ended", still
     * close the cloud call of that Android call, or its media session keeps reconnecting.
     */
    void abandonCallEvent(String encoded) {
        JSONObject event;
        try { event = new JSONObject(encoded); } catch (Exception ignored) { return; }
        if (!"ended".equals(event.optString("state", ""))) return;
        String androidID = event.optString("call_id", "");
        synchronized (lock) {
            if (active != null && CloudCallTarget.owns(active.descriptor.androidID, androidID)) {
                String callUUID = active.descriptor.callUUID;
                active.close();
                active = null;
                BridgeLog.info("standalone_cloud_call_closed_unconfirmed call_uuid="
                        + DebugRedactor.safeIdentifier(callUUID));
            }
        }
    }

    private void closeActive(Descriptor descriptor) {
        synchronized (lock) {
            if (active != null && active.descriptor.same(descriptor)) {
                active.close();
                active = null;
            }
        }
    }

    private final InetSocketAddress pcmEndpoint = new InetSocketAddress("127.0.0.1", 7580);
    private final java.util.function.LongSupplier pcmClock = System::nanoTime;

    /** Spans the RX-only → duplex transition, but never a replacement WebSocket. */
    private static final class UplinkCounters {
        final AtomicLong received = new AtomicLong();
        final AtomicLong invalid = new AtomicLong();
        final AtomicLong transitionDrop = new AtomicLong();
        final AtomicLong accepted = new AtomicLong();
        volatile long lastUp = -1, lastDown = -1;

        String summary() {
            return " ws_rx_packets=" + received.get() + " ws_invalid_packets=" + invalid.get()
                    + " ws_transition_drop=" + transitionDrop.get() + " ws_accepted_packets=" + accepted.get();
        }
    }

    private final class CloudSession implements Runnable, Closeable {
        final Descriptor descriptor;
        final RelayPowerLease power = RelayPower.call(context);
        final CloudCallRetryPolicy.MediaRetry mediaRetry = new CloudCallRetryPolicy.MediaRetry();
        final RelayEgressGate.Generation relayGeneration;
        volatile boolean running = true;
        volatile StandaloneWebSocket webSocket;
        volatile Socket pcm;
        volatile CloudPCMMediaPump mediaPump;
        private volatile UplinkCounters ingress = new UplinkCounters();
        private AtomicLong observedUplink;
        private long lastUplinkBytes, lastUplinkProgress;
        private int uplinkRecoveryRequests;
        private Object pcmRecoveryOwner;
        volatile String mediaProtocol = "";
        volatile boolean mediaStarted;
        volatile boolean earlyMediaAccepted;
        private StandaloneWebSocket carrierActiveOwner;
        private boolean lastCarrierHeld;
        private volatile CloudPCMAudioQueue.Policy audioBufferPolicy = CloudPCMAudioQueue.Policy.automatic();
        private boolean audioBufferPolicyReceived;
        final long earlyMediaDeadline = System.nanoTime() + 120_000_000_000L;
        int sequence;

        CloudSession(Descriptor descriptor) { this(descriptor, RelayEgressGate.shared.generation()); }
        CloudSession(Descriptor descriptor, RelayEgressGate.Generation generation) {
            this.descriptor = descriptor;
            this.relayGeneration = generation;
        }

        @Override public void run() {
            try { connectAndStream(); }
            finally { power.close(); }
        }

        private void connectAndStream() {
            int reconnectFailures = 0;
            while (running && relayGeneration.isCurrent()) {
                power.ensure(android.os.SystemClock.elapsedRealtime());
                StandaloneWebSocket owner = null;
                boolean connected = false;
                try {
                    URI endpoint = URI.create(descriptor.relayURL.replaceFirst("^https", "wss")
                            + "/v1/calls/" + descriptor.callUUID + "/connect?role=agent&token="
                            + URLEncoder.encode(descriptor.secret, "UTF-8"));
                    owner = StandaloneWebSocket.connect(endpoint, "");
                    synchronized (this) {
                        if (!running || !relayGeneration.isCurrent()) { closeSocket(owner); return; }
                        ingress = new UplinkCounters();
                        webSocket = owner;
                    }
                    mediaRetry.authenticated();
                    owner.writeText(status("agent_ready", ""));
                    BridgeLog.info("standalone_cloud_media_connected call_uuid="
                            + DebugRedactor.safeIdentifier(descriptor.callUUID));
                    connected = true;
                    reconnectFailures = 0;
                    try { readLoop(owner); }
                    finally { BridgeLog.info("standalone_cloud_uplink_end" + ingress.summary()); }
                } catch (Exception error) {
                    if (running) {
                        connected = false;
                        reconnectFailures = Math.min(4, reconnectFailures + 1);
                        BridgeLog.error("standalone_cloud_media_disconnected", error);
                        var outcome = mediaRetry.outcome(error, CallRepository.state(descriptor.androidID),
                                android.os.SystemClock.elapsedRealtime());
                        if (outcome != CloudCallRetryPolicy.MediaOutcome.RECONNECT) {
                            // Relay no longer has this call (ended, expired or never stored),
                            // so every reconnect with this secret would be refused again.
                            BridgeLog.info("standalone_cloud_media_abandoned call_uuid="
                                    + DebugRedactor.safeIdentifier(descriptor.callUUID) + " " + CloudCallRetryPolicy.describe(error));
                            synchronized (lock) {
                                if (outcome == CloudCallRetryPolicy.MediaOutcome.STOP_AND_RELEASE && active == this) active = null;
                            }
                            close();
                        }
                    }
                } finally {
                    closeSocket(owner);
                    synchronized (this) {
                        if (webSocket == owner) {
                            webSocket = null;
                            // The next answer/replay must restart PCM for the new socket.
                            mediaStarted = false;
                            releasePCMRecovery();
                            RemoteAudioSessionRegistry.setCloud(pcm, false, "");
                            closeSocket(mediaPump);
                            mediaPump = null;
                            closeSocket(pcm);
                            pcm = null;
                        }
                    }
                }
                if (running) {
                    // A Relay/DO failure or quota exhaustion must not turn into a
                    // 1 Hz request loop. Back off to at most one attempt per 15 s.
                    long delay = connected ? 1_000L : Math.min(15_000L, 1_000L << reconnectFailures);
                    if (!connected) {
                        BridgeLog.info("standalone_cloud_media_retry delay_ms=" + delay
                                + " failures=" + reconnectFailures);
                    }
                    try { Thread.sleep(delay); }
                    catch (InterruptedException interrupted) { Thread.currentThread().interrupt(); return; }
                }
            }
        }

        private void readLoop(StandaloneWebSocket owner) throws Exception {
            UplinkCounters counters = ingress;
            while (running && webSocket == owner) {
                StandaloneWebSocket.Message message = owner.read();
                if (!running || webSocket != owner || !relayGeneration.isCurrent()) return;
                if (message.opcode() == 2) {
                    counters.received.incrementAndGet();
                    CloudPCMMediaPump pump = mediaPump;
                    byte[] payload = decodePCM(message.payload());
                    if (payload == null || payload.length == 0 || payload.length % 320 != 0) {
                        counters.invalid.incrementAndGet();
                    } else if (pump == null || !pump.receive(payload)) {
                        counters.transitionDrop.incrementAndGet();
                    } else {
                        counters.accepted.incrementAndGet();
                        counters.lastUp = android.os.SystemClock.elapsedRealtime();
                        power.ensure(counters.lastUp);
                    }
                    continue;
                }
                JSONObject control = new JSONObject(new String(message.payload(), StandardCharsets.UTF_8));
                String action = control.optString("action", "");
                if (!"answer".equals(action) && !"reject".equals(action) && !"end".equals(action)) continue;
                // The socket token scopes a session; the frame must also name that
                // exact call. Never let a delayed control operate the replacement.
                if (!descriptor.callID.equals(control.optString("call_id"))
                        || !descriptor.callUUID.equalsIgnoreCase(control.optString("call_uuid"))
                        || descriptor.generation != control.optLong("generation", -1)) continue;
                mediaProtocol = control.optString("media_protocol", "");
                earlyMediaAccepted = control.optInt("early_media_version", 0) == 1;
                // Only accept preferences after the authenticated socket + exact
                // call identity checks above. Replays cannot retune a live call.
                if ("answer".equals(action) && !audioBufferPolicyReceived) {
                    audioBufferPolicy = CloudPCMAudioQueue.Policy.fromWire(
                            control.optInt("audio_buffer_version", 0),
                            control.optString("audio_buffer_mode", "automatic"),
                            control.optInt("audio_buffer_ms", 0));
                    audioBufferPolicyReceived = true;
                    BridgeLog.info("cloud_audio_buffer target_ms=" + audioBufferPolicy.minimum * 20
                            + " max_ms=" + audioBufferPolicy.maximum * 20);
                }
                JSONObject command = new JSONObject().put("command_id",
                                control.optString("command_id", UUID.randomUUID().toString()))
                        .put("type", "call_control").put("action", action)
                        .put("call", new JSONObject().put("call_id", descriptor.callID)
                                .put("call_uuid", descriptor.callUUID)
                                .put("generation", descriptor.generation));
                JSONObject result = StandaloneAgentGateway.get(context).executeCloudCommand(command);
                if (!"completed".equals(result.optString("status"))) {
                    // A specific refusal tells the iPhone why; the call keeps ringing here.
                    if ("audio_bridge_unavailable".equals(result.optString("error"))) {
                        owner.writeText(status("answer_unavailable", "audio_bridge_unavailable"));
                        continue;
                    }
                    owner.writeText(status("action_error", result.optString("error", "Telecom command failed")));
                    continue;
                }
                if ("answer".equals(action)) {
                    // An end/configuration/socket replacement may race the gateway ACK.
                    // A historical success must never resurrect the old media session.
                    int state = CallRepository.state(descriptor.androidID);
                    if (!running || webSocket != owner || !relayGeneration.isCurrent()
                            || state < 0 || state == android.telecom.Call.STATE_DISCONNECTING
                            || state == android.telecom.Call.STATE_DISCONNECTED) continue;
                    owner.writeText(status("answer_ok", ""));
                    boolean startMedia = !mediaStarted;
                    mediaStarted = true;
                    // Replays restore the carrier fact even when PCM is still blocked.
                    publishCarrierActive(owner, true);
                    if (startMedia) sessions.execute(() -> runPCM(owner));
                } else {
                    owner.writeText(status("reject".equals(action) ? "rejected" : "ended", ""));
                    running = false;
                }
            }
        }

        private boolean earlyEligible() {
            return earlyMediaAccepted && System.nanoTime() < earlyMediaDeadline && "outgoing".equals(descriptor.direction)
                    && AndroidEarlyMedia.supported(context)
                    && CallRepository.earlyMediaEligible(descriptor.androidID)
                    && CallRepository.state(descriptor.androidID) == android.telecom.Call.STATE_DIALING;
        }

        private boolean duplexEligible() {
            int state = CallRepository.state(descriptor.androidID);
            return state == android.telecom.Call.STATE_ACTIVE || state == android.telecom.Call.STATE_HOLDING;
        }

        private synchronized void publishCarrierActive(StandaloneWebSocket owner, boolean replay) {
            if (owner == null || !running || webSocket != owner || !mediaStarted
                    || !relayGeneration.isCurrent()) return;
            int state = CallRepository.state(descriptor.androidID);
            boolean held = state == android.telecom.Call.STATE_HOLDING;
            if (!held && state != android.telecom.Call.STATE_ACTIVE) return;
            if (mediaPump != null) mediaPump.setHeld(held);
            boolean phaseChanged = carrierActiveOwner != owner || lastCarrierHeld != held;
            if (!replay && !phaseChanged) return;
            // Replaying an answer confirms signaling only. Keep the running PCM
            // watchdog unless the owner or the carrier phase really changed.
            if (phaseChanged) observedUplink = null;
            try {
                owner.writeText(activeStatus(held));
                carrierActiveOwner = owner;
                lastCarrierHeld = held;
                BridgeLog.info("standalone_cloud_carrier_active call_uuid="
                        + DebugRedactor.safeIdentifier(descriptor.callUUID) + " replay=" + replay);
            } catch (Exception error) {
                // The HTTP lifecycle path still runs. A new socket/answer retries the fact.
                BridgeLog.error("standalone_cloud_carrier_state_failed", error);
            }
        }

        private boolean ownsDuplex(StandaloneWebSocket owner, Socket connection) {
            return running && webSocket == owner && mediaStarted && relayGeneration.isCurrent()
                    && pcm == connection && !connection.isClosed();
        }

        private synchronized boolean recoveryDue(StandaloneWebSocket owner, Socket connection, AtomicLong up, long bytes) {
            if (!ownsDuplex(owner, connection) || uplinkRecoveryRequests >= 3) return false;
            if (CallRepository.state(descriptor.androidID) != android.telecom.Call.STATE_ACTIVE) {
                observedUplink = null; // Held time cannot count against a newly resumed call.
                return false;
            }
            long now = pcmClock.getAsLong();
            if (observedUplink != up || bytes != lastUplinkBytes) {
                observedUplink = up;
                lastUplinkBytes = bytes;
                lastUplinkProgress = now;
                return false;
            }
            if (now - lastUplinkProgress < 5_000_000_000L) return false;
            lastUplinkProgress = now;
            uplinkRecoveryRequests++; // Per-call budget survives socket and bridge replacement.
            BridgeLog.info("standalone_cloud_uplink_stalled attempt=" + uplinkRecoveryRequests + ingress.summary());
            return true;
        }

        /** Ask the peer to recover its sender. Never re-answer, hang up, or replace working downlink. */
        private void checkUplink(StandaloneWebSocket owner, Socket connection, AtomicLong up) {
            long bytes = up.get(); // Valid network bytes only. Silence counts; concealment does not.
            if (!recoveryDue(owner, connection, up, bytes)) return;
            // Do not hold the session lock during network writes. close() must be
            // able to interrupt a blocked write even when the Relay is unreachable.
            try {
                for (String value : new String[]{"active", "uplink_stalled"}) {
                    if (!ownsDuplex(owner, connection) || up.get() != bytes
                            || CallRepository.state(descriptor.androidID) != android.telecom.Call.STATE_ACTIVE) return;
                    owner.writeText(value.equals("active") ? activeStatus(false) : status(value, ""));
                }
            } catch (Exception error) {
                BridgeLog.error("standalone_cloud_uplink_hint_failed", error);
            }
        }

        /** Preserve this call's ownership while live signaling replaces established audio.
         * This does not mark PCM active and is bounded by runPCM's startup deadline. */
        private void beginPCMRecovery(StandaloneWebSocket owner) {
            if (pcmRecoveryOwner == null && running && webSocket == owner && relayGeneration.isCurrent()
                    && duplexEligible() && !descriptor.androidID.isEmpty()) {
                pcmRecoveryOwner = new Object();
                RemoteAudioSessionRegistry.ownCall(pcmRecoveryOwner, descriptor.androidID);
            }
        }

        private void releasePCMRecovery() {
            Object previous = pcmRecoveryOwner;
            pcmRecoveryOwner = null;
            if (previous != null) RemoteAudioSessionRegistry.releaseCall(previous);
        }

        private void runPCM(StandaloneWebSocket owner) {
            long startupDeadline = 0; // Retry budget begins when duplex is actually needed.
            Socket connection = null;
            Boolean receiveOnly = null;
            boolean earlyFailed = false;
            int pcmAttempt = 0;
            long lastDiagnostic = 0;
            long handoffDeadline = 0;
            int handoffRetries = 0;
            AtomicLong duplexUp = null;
            UplinkCounters counters = ingress;
            try {
                while (running && webSocket == owner && mediaStarted && relayGeneration.isCurrent()) {
                    bindOutgoing(descriptor);
                    boolean duplex = duplexEligible();
                    // Also recover if a Telecom event was dropped; do this before any
                    // potentially blocking audio connection/read operation.
                    publishCarrierActive(owner, false);
                    boolean early = !duplex && !earlyFailed && earlyEligible();
                    // Revoke the old media before opening a new direction. This
                    // loop also observes Telecom independently of slow Relay POSTs.
                    if (connection != null && (receiveOnly ? !early : !duplex)) {
                        synchronized (this) {
                            if (pcm == connection) {
                                if (duplex) { beginPCMRecovery(owner); startupDeadline = 0; }
                                pcm = null;
                                RemoteAudioSessionRegistry.setCloud(connection, false, "");
                                closeSocket(mediaPump); mediaPump = null;
                            }
                        }
                        closeSocket(connection); connection = null;
                        if (Boolean.TRUE.equals(receiveOnly) && duplex) {
                            // The loopback bridge releases its exclusive client only after
                            // recorder teardown. Yield once before requesting duplex.
                            handoffDeadline = pcmClock.getAsLong() + 1_000_000_000L;
                            handoffRetries = 0;
                            Thread.sleep(50);
                            continue;
                        }
                        if (Boolean.TRUE.equals(receiveOnly) && !duplex)
                            owner.writeText(status("early_media_unavailable", "运营商下行已停止"));
                    }
                    if (connection == null && (duplex || early)) {
                        final boolean rxOnly = early;
                        if (!rxOnly && startupDeadline == 0) startupDeadline = pcmClock.getAsLong() + 45_000_000_000L;
                        final Socket next = new Socket();
                        var diagnosticUp = new AtomicLong();
                        var diagnosticDown = new AtomicLong();
                        var telemetry = PCMRelayTelemetry.begin(descriptor.androidID, diagnosticUp, diagnosticDown, "云端");
                        PCMRelayTelemetry.observeCloud(telemetry, counters.received, counters.invalid, counters.transitionDrop, rxOnly);
                        String pcmPhase = "connect";
                        pcmAttempt++;
                        try {
                            next.connect(pcmEndpoint, 2_000);
                            next.setTcpNoDelay(true); next.setSoTimeout(5_000);
                            OutputStream output = next.getOutputStream();
                            output.write(rxOnly ? "AIRSIMRX01\n".getBytes(StandardCharsets.US_ASCII)
                                    : HandsfreeHello.duplex(next, descriptor.androidID));
                            output.flush();
                            pcmPhase = "handshake";
                            byte[] ready = new byte[11];
                            new DataInputStream(next.getInputStream()).readFully(ready);
                            if (!"AIRSIMREADY".equals(new String(ready, StandardCharsets.US_ASCII)))
                                throw new java.io.IOException("PCM handshake failed");
                            next.setSoTimeout(0);
                            pcmPhase = "stream_setup";
                            BridgeLog.info("standalone_pcm_ready attempt=" + pcmAttempt + " receive_only=" + rxOnly);
                            synchronized (this) {
                                if (!running || webSocket != owner || !mediaStarted || !relayGeneration.isCurrent()
                                        || (rxOnly ? !earlyEligible() : !duplexEligible())) {
                                    PCMRelayTelemetry.end(telemetry);
                                    closeSocket(next);
                                    if (rxOnly && duplexEligible()) {
                                        // Telecom reached ACTIVE while the RX-only READY was in flight.
                                        beginPCMRecovery(owner);
                                        handoffDeadline = pcmClock.getAsLong() + 1_000_000_000L;
                                        handoffRetries = 0;
                                    }
                                    continue;
                                }
                                pcm = next;
                                // Early-media capability still requires READY. Carrier ACTIVE
                                // is reported separately from the audio handshake above.
                                if (rxOnly) owner.writeText(status("early_media_ready_v1", ""));
                                else publishCarrierActive(owner, false);
                                boolean[] first = {true};
                                mediaPump = new CloudPCMMediaPump(next.getInputStream(), output, frame -> {
                                    if (!running || pcm != next || webSocket != owner
                                            || (rxOnly ? !earlyEligible() : !duplexEligible())) return;
                                    owner.writeBinary(encodePCM(frame));
                                    counters.lastDown = android.os.SystemClock.elapsedRealtime();
                                    power.ensure(counters.lastDown);
                                    diagnosticDown.addAndGet(frame.length);
                                    if (first[0]) {
                                        first[0] = false;
                                        BridgeLog.info("standalone_pcm_first_frame receive_only=" + rxOnly);
                                        owner.writeText(status("pcm_first_frame", ""));
                                    }
                                }, error -> {
                                    if (running && pcm == next && webSocket == owner) {
                                        BridgeLog.error("standalone_pcm_bridge_failed phase=stream", error);
                                        // Keep signaling alive even when optional early media fails.
                                        closeSocket(next);
                                    }
                                }, sessions, rxOnly, audioBufferPolicy);
                                mediaPump.observe(telemetry, null, diagnosticUp);
                                if (!rxOnly) mediaPump.setHeld(CallRepository.state(descriptor.androidID)
                                        == android.telecom.Call.STATE_HOLDING);
                                PCMRelayTelemetry.ready(telemetry);
                                mediaPump.start();
                                // Bind the replacement first: no moment without an owner,
                                // even if an older timeout is already queued on the main thread.
                                RemoteAudioSessionRegistry.setCloud(next, true, descriptor.androidID);
                                releasePCMRecovery();
                            }
                            connection = next; receiveOnly = rxOnly;
                            if (!rxOnly) {
                                duplexUp = diagnosticUp;
                                handoffDeadline = 0;
                            }
                        } catch (Exception error) {
                            closeSocket(next);
                            long now = pcmClock.getAsLong();
                            if (!rxOnly && handoffDeadline != 0 && now < handoffDeadline && now < startupDeadline
                                    && handoffRetries < 2 && "handshake".equals(pcmPhase)
                                    && (error instanceof java.io.EOFException || error instanceof java.net.SocketException)
                                    && running && webSocket == owner && relayGeneration.isCurrent() && duplexEligible()) {
                                PCMRelayTelemetry.end(telemetry);
                                handoffRetries++;
                                BridgeLog.info("standalone_pcm_handoff_retry attempt=" + handoffRetries);
                                Thread.sleep(100L * handoffRetries);
                                continue;
                            }
                            PCMRelayTelemetry.failed(telemetry); PCMRelayTelemetry.end(telemetry);
                            if (pcmAttempt == 1 || now - lastDiagnostic >= 5_000_000_000L || rxOnly
                                    || now > startupDeadline) {
                                lastDiagnostic = now;
                                BridgeLog.error("standalone_pcm_start_failed phase=" + pcmPhase
                                        + " attempt=" + pcmAttempt + " receive_only=" + rxOnly, error);
                            }
                            if (rxOnly) {
                                earlyFailed = true;
                                owner.writeText(status("early_media_unavailable", "此设备未提供可用的运营商下行音频"));
                            } else if (pcmClock.getAsLong() > startupDeadline) throw error;
                        }
                    }
                    if (connection != null && connection.isClosed()) {
                        if (Boolean.TRUE.equals(receiveOnly)) {
                            earlyFailed = true;
                            owner.writeText(status("early_media_unavailable", "运营商下行已停止"));
                        }
                        synchronized (this) {
                            if (pcm == connection) {
                                if (duplex) { beginPCMRecovery(owner); startupDeadline = 0; }
                                pcm = null;
                                RemoteAudioSessionRegistry.setCloud(connection, false, "");
                                closeSocket(mediaPump); mediaPump = null;
                            }
                        }
                        connection = null;
                    }
                    if (connection != null && !receiveOnly) checkUplink(owner, connection, duplexUp);
                    Thread.sleep(connection == null && duplex ? 750 : 50);
                }
            } catch (Exception error) {
                if (running && webSocket == owner) BridgeLog.error("standalone_pcm_bridge_failed", error);
            } finally {
                synchronized (this) {
                    if (webSocket == owner) {
                        releasePCMRecovery();
                        RemoteAudioSessionRegistry.setCloud(pcm, false, "");
                        closeSocket(mediaPump); mediaPump = null; closeSocket(pcm); pcm = null;
                        mediaStarted = false;
                    }
                }
            }
        }

        private byte[] encodePCM(byte[] payload) {
            if (!"airsim-pcm-v1".equalsIgnoreCase(mediaProtocol)) return payload;
            ByteBuffer wire = ByteBuffer.allocate(20 + payload.length).order(ByteOrder.BIG_ENDIAN);
            wire.put(new byte[]{'A', 'S', 'P', 'M'}).put((byte) 1).put((byte) 0).putShort((short) 20)
                    .putInt(sequence++).putLong(System.currentTimeMillis()).put(payload);
            return wire.array();
        }

        private byte[] decodePCM(byte[] wire) {
            if (wire.length < 4 || wire[0] != 'A' || wire[1] != 'S' || wire[2] != 'P' || wire[3] != 'M') return wire;
            if (wire.length != 340 || wire[4] != 1 || ByteBuffer.wrap(wire, 6, 2).order(ByteOrder.BIG_ENDIAN).getShort() != 20) {
                return null; // A malformed media packet must not tear down call signaling.
            }
            return java.util.Arrays.copyOfRange(wire, 20, wire.length);
        }

        private String activeStatus(boolean held) throws Exception {
            return new JSONObject(status("active", ""))
                    .put("carrier_state", held ? "held" : "active")
                    .put("uplink_bundle_frames", 4).toString();
        }

        private String status(String value, String message) throws Exception {
            JSONObject result = new JSONObject().put("status", value).put("call_id", descriptor.callID)
                    .put("call_uuid", descriptor.callUUID).put("generation", descriptor.generation);
            if (!message.isEmpty()) result.put("message", message);
            return result.toString();
        }

        @Override public synchronized void close() {
            running = false;
            power.close();
            mediaStarted = false;
            synchronized (descriptor) {
                if (descriptor.outgoingObservation != null) descriptor.outgoingObservation.close();
            }
            releasePCMRecovery();
            RemoteAudioSessionRegistry.setCloud(pcm, false, "");
            closeSocket(webSocket);
            closeSocket(mediaPump);
            closeSocket(pcm);
        }
    }

    private static final class Descriptor {
        final String callID;
        final String callUUID;
        final long generation;
        final String secret;
        final String relayURL;
        final String direction;
        CallRepository.OutgoingCallObservation outgoingObservation;
        volatile String androidID;

        Descriptor(String callID, String callUUID, long generation, String secret,
                   String relayURL, String direction, String androidID) {
            this.callID = callID;
            this.callUUID = callUUID;
            this.generation = generation <= 0 ? 1 : generation;
            this.secret = secret;
            this.relayURL = relayURL;
            this.direction = direction;
            this.androidID = androidID;
        }

        static Descriptor from(JSONObject call) {
            Descriptor result = new Descriptor(call.optString("call_id"), call.optString("call_uuid"),
                    call.optLong("generation", 1), call.optString("call_secret"),
                    call.optString("relay_url"), call.optString("direction", "outgoing"), "");
            result.validate();
            return result;
        }

        static Descriptor incoming(JSONObject registration, String androidID) {
            byte[] secret = new byte[32];
            new SecureRandom().nextBytes(secret);
            StringBuilder encoded = new StringBuilder(64);
            for (byte value : secret) encoded.append(String.format("%02x", value & 0xff));
            // Telecom assigns a UUID. Share it across LAN, iPhone and Watch pushes.
            // Keep compatibility with older/custom repositories using non-UUID IDs.
            String incomingUUID;
            try { incomingUUID = UUID.fromString(androidID).toString(); }
            catch (IllegalArgumentException invalid) { incomingUUID = UUID.randomUUID().toString(); }
            Descriptor result = new Descriptor(androidID, incomingUUID, 1,
                    encoded.toString(), registration.optString("relay_url"), "incoming", androidID);
            result.validate();
            return result;
        }

        private void validate() {
            if (callID.isBlank() || callUUID.isBlank() || secret.isBlank()) {
                throw new IllegalArgumentException("云端通话描述缺少身份或密钥");
            }
            URI relay = URI.create(relayURL);
            if (!"https".equalsIgnoreCase(relay.getScheme()) || relay.getHost() == null
                    || relay.getRawUserInfo() != null) {
                throw new IllegalArgumentException("云端通话 Relay 必须是无凭据的 HTTPS 地址");
            }
        }

        boolean same(Descriptor other) { return other != null && callUUID.equalsIgnoreCase(other.callUUID); }
    }

    private static JSONObject identity(JSONObject registration) throws Exception {
        return new JSONObject().put("device_id", registration.getString("device_id"))
                .put("agent_id", registration.getString("android_agent_id"))
                .put("device_secret", registration.getString("device_secret"));
    }

    private static String phase(String state) {
        return switch (state) {
            case "incoming" -> "ringing";
            case "dialing", "alerting" -> "connecting";
            case "active", "held" -> "active";
            case "ended" -> "ended";
            default -> "";
        };
    }

    private static void closeSocket(Object value) {
        if (value instanceof Closeable closeable) {
            try { closeable.close(); } catch (Exception ignored) {}
        }
    }

    @Override public void close() {
        synchronized (lock) {
            if (active != null) active.close();
            active = null;
            incomingIdentities.clear();
        }
    }
}
