package com.airsim.phonecontrol;

import android.content.Intent;
import android.net.Uri;
import android.telecom.Call;
import android.telecom.DisconnectCause;
import android.telecom.InCallService;
import android.os.Handler;
import android.os.Looper;

import java.util.Map;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicLong;

public final class AirSIMInCallService extends InCallService {
    private static volatile AirSIMInCallService instance;
    private static final Handler MAIN = new Handler(Looper.getMainLooper());
    private final ExecutorService network = Executors.newSingleThreadExecutor();
    private final Map<Call, Call.Callback> callbacks = new ConcurrentHashMap<>();
	private final Map<Call, String> callStates = new ConcurrentHashMap<>();
    private final AtomicLong events = new AtomicLong();
    private final CallEventDeduplicator deduplicator = new CallEventDeduplicator();
    private final CarrierReleaseEvidence.Scope releaseScope = new CarrierReleaseEvidence.Scope();
	private LocalCallAudioController localAudio;

    private final RemoteOutputTail outputTail = new RemoteOutputTail();
    private long scheduledTailDeadline;
    private int lastAudioRoute = -1;

    @Override public void onCallAudioStateChanged(android.telecom.CallAudioState state) {
        super.onCallAudioStateChanged(state);
        if (instance != this || localAudio == null) return;
        if (state != null && state.getRoute() == lastAudioRoute) return;
        if (state != null) lastAudioRoute = state.getRoute();
        updateLocalAudioPolicy();
        // Reassert only the already-owned policy through the same Root/Shizuku coordinator.
        localAudio.reassertIfSilencing();
    }

    @Override
    public void onCallAdded(Call call) {
        super.onCallAdded(call);
		instance = this;
		if (localAudio == null) localAudio = new LocalCallAudioController(this);
        String callId = CallRepository.add(call);
        BridgeLog.info("telecom_call_added call_id=" + DebugRedactor.safeIdentifier(callId)
                + " direction=" + direction(call) + " state=" + TelecomStateMapper.toWireState(call.getState()));
        Call.Callback callback = new Call.Callback() {
            @Override public void onStateChanged(Call changed, int state) { emit(changed, state); }
            @Override public void onDetailsChanged(Call changed, Call.Details details) { emit(changed, changed.getState()); }
        };
        callbacks.put(call, callback);
        call.registerCallback(callback);
        AgentWatchdogService.start(this);
        emit(call, call.getState());
        if ("incoming".equals(direction(call)) && call.getState() == Call.STATE_RINGING) {
            showFullScreenIncoming(callId);
        }
    }

    @Override
    public void onCallRemoved(Call call) {
        long observedAt = System.currentTimeMillis();
        String callId = CallRepository.id(call);
        CallRepository.revokeEarlyMedia(callId);
        CallDiagnostics.changed(this, callId, direction(call), "ended");
        Call.Details details = call.getDetails();
        DisconnectCause disconnect = details == null ? null : details.getDisconnectCause();
        BridgeLog.info("telecom_call_removed call_id=" + DebugRedactor.safeIdentifier(callId)
                + " raw_state=" + call.getState()
                + " connect_time_ms=" + (details == null ? 0 : details.getConnectTimeMillis())
                + " disconnect_code=" + (disconnect == null ? "none" : disconnect.getCode()));
        boolean missed = "incoming".equals(direction(call))
                && (details == null || details.getConnectTimeMillis() == 0);
        int slot = slotIndex(call);
        emit(callId, direction(call), "ended", number(call), slot, missed,
                releaseProbe(callId, direction(call), details, slot, observedAt));
		deduplicator.remove(callId);
		callStates.remove(call);
		updateLocalAudioPolicy();
        Call.Callback callback = callbacks.remove(call);
        if (callback != null) call.unregisterCallback(callback);
        CallRepository.remove(call);
        BridgeNotification.clearCall(this, callId);
        super.onCallRemoved(call);
    }

    private void emit(Call call, int state) {
        long observedAt = System.currentTimeMillis();
        CallRepository.earlyMediaCallStateChanged(CallRepository.id(call), state);
        String wireState = TelecomStateMapper.toWireState(state);
        CallDiagnostics.changed(this, CallRepository.id(call), direction(call), wireState);
		callStates.put(call, wireState);
		updateLocalAudioPolicy();
        String callId = CallRepository.id(call);
        String callDirection = direction(call);
        String callNumber = number(call);
        BridgeNotification.showCall(this, callId, callDirection,
                AppConfig.mode(this), wireState, callNumber);
        Call.Details details = call.getDetails();
        DisconnectCause disconnect = details == null ? null : details.getDisconnectCause();
        BridgeLog.debug("telecom_state_changed call_id=" + DebugRedactor.safeIdentifier(callId)
                + " direction=" + callDirection + " state=" + wireState
                + " raw_state=" + state
                + " connect_time_ms=" + (details == null ? 0 : details.getConnectTimeMillis())
                + " disconnect_code=" + (disconnect == null ? "none" : disconnect.getCode()));
        if (!"unknown".equals(wireState) && deduplicator.shouldSend(callId, callDirection, wireState, callNumber)) {
			boolean missed = "incoming".equals(callDirection)
                    && (wireState.equals("ended") || wireState.equals("ending"))
                    && (details == null || details.getConnectTimeMillis() == 0);
            int slot = slotIndex(call);
            if (state == Call.STATE_ACTIVE) releaseScope.activeSlot(callId, slot);
            emit(callId, callDirection, wireState, callNumber, slot, missed,
                    state == Call.STATE_DISCONNECTED
                            ? releaseProbe(callId, callDirection, details, slot, observedAt) : null);
		}
    }

	private void updateLocalAudioPolicy() {
		if (localAudio == null || instance != this) return;
        java.util.List<String> liveCalls = new java.util.ArrayList<>();
        boolean relayingAudio = false;
        String policy = AppConfig.callAudioVolumePolicy(this);
        boolean isolateLocal = "isolate_local".equals(policy);
        boolean outputOnly = "output_only".equals(policy);
        boolean vendor = "vendor_rx".equals(policy);
        boolean allowDialing = !vendor && !isolateLocal && !"minimum_with_mic_mute".equals(policy) && (outputOnly
                || !"samsung".equalsIgnoreCase(android.os.Build.MANUFACTURER));
        for (Map.Entry<Call, String> item : callStates.entrySet()) {
            if (!"ended".equals(item.getValue())) liveCalls.add(CallRepository.id(item.getKey()));
            // A prepared incoming PCM connection is not an answered call. Also do not
            // treat STATE_DISCONNECTING (mapped to dialing by the legacy wire protocol)
            // as permission to re-mute while hangup/media cleanup is still asynchronous.
            if (item.getKey().getState() != Call.STATE_DISCONNECTING
                    && ((allowDialing && "dialing".equals(item.getValue())) || "active".equals(item.getValue())
                    || (!vendor && "held".equals(item.getValue())))) relayingAudio = true;
        }
        java.util.Collections.sort(liveCalls);
        String transports = RemoteAudioSessionRegistry.diagnostic();
        boolean ownsRemoteCall = RemoteAudioSessionRegistry.ownsCall(liveCalls);
        // Notification presentation mode never proves remote audio ownership. Only
        // the unique, authenticated call with a ready PCM owner may silence output.
        // Media loss while the carrier call is active restores local audio. A
        // confirmed teardown may retain the existing policy for at most two seconds.
        // Physical isolation includes the microphone after answer; PCM gain is untouched.
        // Audio ownership is independent of the presentation mode: when the
        // authenticated iPhone owns the media, Android must mute its local output
        // in both remote_silent and local_and_push. The mode controls presentation
        // and is persisted/forwarded separately.
        boolean shouldSilence = relayingAudio && ownsRemoteCall;
        String policyTransport = RemoteAudioSessionRegistry.streamPolicy();
        Call sole = callStates.size() == 1 ? callStates.keySet().iterator().next() : null;
        String soleID = sole == null ? null : CallRepository.id(sole);
        releaseScope.observe(soleID, callStates.size(), sole != null && sole.getState() == Call.STATE_ACTIVE
                && RemoteAudioSessionRegistry.ownsVoWLAN(soleID));
        boolean terminal = sole != null && (sole.getState() == Call.STATE_DISCONNECTING
                || sole.getState() == Call.STATE_DISCONNECTED);
        boolean retaining = !vendor && !isolateLocal && !outputOnly && outputTail.update(sole == null ? "" : CallRepository.id(sole),
                terminal, shouldSilence, policyTransport, System.nanoTime() / 1_000_000L);
        if (retaining) {
            shouldSilence = true;
            policyTransport = outputTail.transport();
            if (scheduledTailDeadline != outputTail.deadline()) {
                scheduledTailDeadline = outputTail.deadline();
                MAIN.postDelayed(this::updateLocalAudioPolicy, RemoteOutputTail.MAX_MILLIS);
            }
        } else if (!terminal) { scheduledTailDeadline = 0; }
        BridgeLog.info("local_audio_policy mode=" + AppConfig.mode(this)
                + " silence=" + shouldSilence);
        localAudio.update(shouldSilence, policyTransport);
        // Multiple native calls cannot safely share a global mute-repair decision.
        localAudio.updateWatchdog(shouldSilence,
                liveCalls.toString() + transports, transports);
	}

    @Override public void onBringToForeground(boolean showDialpad){super.onBringToForeground(showDialpad);String id=CallRepository.firstId();if(!id.isEmpty())showFullScreenIncoming(id);}

    private void showFullScreenIncoming(String callId) {
        try {
            Intent intent = new Intent(this, CallScreenActivity.class)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
                            | Intent.FLAG_ACTIVITY_CLEAR_TOP
                            | Intent.FLAG_ACTIVITY_SINGLE_TOP)
                    .putExtra(CallScreenActivity.EXTRA_CALL_ID, callId);
            startActivity(intent);
            BridgeLog.info("incoming_full_screen_requested");
        } catch (RuntimeException error) {
            BridgeLog.error("incoming_full_screen_failed", error);
        }
    }

    static android.telecom.CallAudioState localAudioState() {
        AirSIMInCallService active = instance;
        return active == null ? null : active.getCallAudioState();
    }
    static void localMicrophoneMuted(boolean muted) {
        AirSIMInCallService active = instance;
        if (active == null) throw new IllegalStateException("通话音频服务尚未连接");
        active.setMuted(muted);
    }
    static void localAudioRoute(int route) {
        AirSIMInCallService active = instance;
        android.telecom.CallAudioState state = localAudioState();
        if (active == null || state == null || (state.getSupportedRouteMask() & route) == 0)
            throw new IllegalStateException("该音频设备当前不可用");
        active.setAudioRoute(route);
    }

    /** Main-thread settings change. Both operations enqueue work on the same serial bridge worker. */
    static void volumePreferenceChanged(android.content.Context context) {
        AirSIMInCallService active = instance;
        String policy = AppConfig.callAudioVolumePolicy(context);
        boolean answeredOnly = "minimum_with_mic_mute".equals(policy) || "vendor_rx".equals(policy);
        if (active != null && answeredOnly) {
            // An old dialing or teardown volume request cannot authorize a new microphone mute.
            active.outputTail.clear();
            active.updateLocalAudioPolicy();
        }
        ShizukuBridgeManager.get(context).refreshCallAudioVolumePolicy();
        // On opt-out, install the ordinary policy before requesting e.g. ringing-tone reduction.
        if (active != null && !answeredOnly) active.updateLocalAudioPolicy();
    }

    public static void refreshAudioPolicy() {
        AirSIMInCallService active = instance;
        if (active != null) MAIN.post(active::updateLocalAudioPolicy);
    }

    private int slotIndex(Call call) {
        Call.Details details = call.getDetails();
        return details == null ? -1 : DefaultCallAccount.slotIndex(this, details.getAccountHandle());
    }

    private CompletableFuture<Boolean> releaseProbe(String id, String direction, Call.Details details,
                                                     int slot, long observedAt) {
        DisconnectCause cause = details == null ? null : details.getDisconnectCause();
        boolean remote = cause != null && (cause.getCode() == DisconnectCause.REMOTE
                || cause.getCode() == DisconnectCause.ERROR);
        Integer confirmedSlot = releaseScope.take(id, direction, remote, slot);
        if (confirmedSlot == null || !RuntimeMode.isStandalone(this)) return null;
        boolean explicit = CarrierReleaseEvidence.explicit(cause.getReason())
                || CarrierReleaseEvidence.explicit(cause.getDescription());
        return CarrierReleaseEvidence.probe(explicit, confirmedSlot, details.getConnectTimeMillis(), observedAt,
                android.os.Build.HARDWARE, () -> ShizukuBridgeManager.recentBearerRelease(confirmedSlot, observedAt));
    }

    private void emit(String callId, String direction, String state, String number, int slotIndex,
                      boolean missed, CompletableFuture<Boolean> probe) {
        com.airsim.phonecontrol.voble.VoBLEGatewayService.publishCallState(
                this, callId, direction, state, number);
        String eventId = Long.toString(System.currentTimeMillis()) + "-" + events.incrementAndGet();
        String json = WireJson.callEvent(eventId, callId, direction, state, number, AppConfig.mode(this),
                slotIndex, missed);
        network.execute(() -> {
            try {
                boolean resourceUnavailable = CarrierReleaseEvidence.confirmed(probe);
                if (resourceUnavailable) CallDiagnostics.bearerReleased(this, callId);
                new AgentClient(this).sendEvent(json, resourceUnavailable);
                BridgeLog.info("call_event_sent state=" + state + " call_id=" + DebugRedactor.safeIdentifier(callId));
            } catch (Exception error) {
                BridgeLog.error("call_event_failed state=" + state, error);
            }
        });
    }

    private static String direction(Call call) {
        if (call.getState() == Call.STATE_RINGING) return "incoming";
        Call.Details details = call.getDetails();
        return details != null && details.getCallDirection() == Call.Details.DIRECTION_INCOMING ? "incoming" : "outgoing";
    }

    private static String number(Call call) {
        Call.Details details = call.getDetails();
        Uri handle = details == null ? null : details.getHandle();
        return handle == null ? "" : CallerNumber.display(handle.toString());
    }

    @Override public void onDestroy() {
        outputTail.clear();
		BridgeLog.info("incall_service_destroyed");
		if (localAudio != null) {
            localAudio.updateWatchdog(false, "", "");
            localAudio.update(false);
        }
        if (instance == this) instance = null;
        // Telecom may unbind immediately after onCallRemoved. Drain the terminal
        // event even when the bounded evidence check is still in progress.
        if (RuntimeMode.isStandalone(this)) network.shutdown();
        else network.shutdownNow();
        super.onDestroy();
    }
}
