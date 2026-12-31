package com.airsim.bridge;

import android.media.AudioAttributes;
import android.media.AudioDeviceInfo;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.AudioTrack;
import android.os.Build;
import android.os.Process;
import android.os.SystemClock;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.lang.reflect.Field;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.NetworkInterface;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.util.Arrays;
import java.util.Enumeration;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicBoolean;

public final class PhoneAudioBridge {
    enum PlaybackRoute {
        CALL_REDIRECT,
        SAMSUNG_TAG,
        TELEPHONY_DEVICE,
        UNSUPPORTED
    }

    private static final int SAMPLE_RATE = 8000;
    private static final int CHANNEL_IN = AudioFormat.CHANNEL_IN_MONO;
    private static final int CHANNEL_OUT = AudioFormat.CHANNEL_OUT_MONO;
    private static final int ENCODING = AudioFormat.ENCODING_PCM_16BIT;
    private static final int ROUTE_VERIFY_TIMEOUT_MS = 2000;
    private static final int ZERO_WRITE_RETRY_MS = 5;
    private static final int MAX_ZERO_WRITE_RETRIES = 50;

    private PhoneAudioBridge() {}

    public static void main(String[] argv) {
        long started = SystemClock.elapsedRealtime();
        BridgeStats stats = new BridgeStats();
        try {
            BridgeArguments arguments = BridgeArguments.parse(argv);
            serve(arguments, started, stats);
        } catch (Throwable error) {
            emit(started, "bridge_error", Map.of(
                "error_class", error.getClass().getName(),
                "error_message", safeMessage(error),
                "result", "error"));
            error.printStackTrace(System.err);
            System.exit(2);
        }
    }

    static int captureSource() {
        return 3;
    }

    // Some HUAWEI/HONOR ROMs (e.g. HUAWEI C5 LTE / BJS5-AL00, Android 12) cannot
    // initialize an AudioRecord on VOICE_DOWNLINK(3): getState() returns
    // STATE_UNINITIALIZED even though Telephony Rx is present. VOICE_CALL(4) can be
    // initialized and bound to Telephony Rx on the same device and still captures
    // the downlink (far-end) call audio. Only fall back when the preferred source
    // fails to initialize; non-affected devices keep the original path unchanged.
    private static final int VOICE_CALL_SOURCE = 4;
    private static final java.util.concurrent.atomic.AtomicBoolean captureFallbackReported =
            new java.util.concurrent.atomic.AtomicBoolean();

    static AudioRecord createAudioRecord(int bufferSize) {
        return createAudioRecord(bufferSize, SAMPLE_RATE, 0);
    }

    private static int captureBuffer(int rate) {
        return AudioRecord.getMinBufferSize(rate, CHANNEL_IN, ENCODING);
    }

    private static TelephonyDownlinkProfile captureProfile(AudioDeviceInfo rx) {
        if (rx == null) throw new IllegalStateException("Telephony Rx unavailable");
        return TelephonyDownlinkProfile.select(rx.getSampleRates(), rx.getChannelCounts(), rx.getEncodings(),
                PhoneAudioBridge::captureBuffer);
    }

    private static AudioRecord buildAttributedRecord(int source, int bufferSize, int rate) {
        return new AudioRecord.Builder()
            .setContext(new ShellAttributionContext())
            .setAudioSource(source)
            .setAudioFormat(new AudioFormat.Builder()
                .setEncoding(ENCODING)
                .setSampleRate(rate)
                .setChannelMask(CHANNEL_IN)
                .build())
            .setBufferSizeInBytes(bufferSize)
            .build();
    }

    private static AudioRecord createAudioRecord(int bufferSize, int rate, long started) {
        int uid = Process.myUid();
        boolean attributed = false;
        if (Build.VERSION.SDK_INT >= 31 && ShellAttributionContext.packageNameForUid(uid) != null) {
            // Inspect the loaded outer class. Class.forName("AudioRecord$Builder")
            // would incorrectly find android.jar's Stub Builder beside a Builder-free fixture.
            for (Class<?> nested : AudioRecord.class.getDeclaredClasses()) {
                if (nested.getName().equals(AudioRecord.class.getName() + "$Builder")) {
                    attributed = true;
                    break;
                }
            }
        }
        // Keep native permission/construction failures visible; do not retry them
        // through the un-attributed constructor that caused the original rejection.
        AudioRecord recorder = attributed
                ? buildAttributedRecord(captureSource(), bufferSize, rate)
                : new AudioRecord(captureSource(), rate, CHANNEL_IN, ENCODING, bufferSize);
        if (recorder.getState() == AudioRecord.STATE_INITIALIZED) return recorder;
        recorder.release();
        recorder = attributed
                ? buildAttributedRecord(VOICE_CALL_SOURCE, bufferSize, rate)
                : new AudioRecord(VOICE_CALL_SOURCE, rate, CHANNEL_IN, ENCODING, bufferSize);
        if (recorder.getState() == AudioRecord.STATE_INITIALIZED
                && captureFallbackReported.compareAndSet(false, true)) {
            Map<String, Object> fields = new LinkedHashMap<>();
            fields.put("builder", Build.MANUFACTURER + "/" + Build.DEVICE);
            fields.put("preferred_source", captureSource());
            fields.put("fallback_source", VOICE_CALL_SOURCE);
            fields.put("result", "ok");
            emit(started, "capture_source_fallback", fields);
        }
        return recorder;
    }

    static int playbackUsage() {
        return AudioAttributes.USAGE_VOICE_COMMUNICATION;
    }

    static String[] playbackTags() {
        return new String[] {"VOICE_TX"};
    }

    static PlaybackRoute playbackRoute(
            boolean samsungTagAvailable, boolean telephonyDeviceAvailable) {
        if (samsungTagAvailable) return PlaybackRoute.SAMSUNG_TAG;
        if (telephonyDeviceAvailable) return PlaybackRoute.TELEPHONY_DEVICE;
        return PlaybackRoute.UNSUPPORTED;
    }

    static long listenerRetryDelayMillis(int consecutiveFailures) {
        int boundedFailures = Math.max(1, Math.min(consecutiveFailures, 20));
        return Math.min(5000L, boundedFailures * 250L);
    }

    static boolean voiceTxRouteTimedOut(
            boolean routeVerified, long firstPlaybackAt, long now) {
        return !routeVerified
            && firstPlaybackAt != 0
            && now - firstPlaybackAt >= ROUTE_VERIFY_TIMEOUT_MS;
    }

    // HONOR/HUAWEI framework audit NPE, seen on Android 16 (AMG-AN00),
    // Android 17 (BVL-AN00, MagicOS 11) and older MagicOS builds such as
    // Magic3 Pro (ELZ-AN00/ELZ-AN10, Android 14). The ROM calls
    // ActivityThread.currentApplication() inside AudioRecord.startRecording()
    // and requireNonNull()s the result; an app_process helper has no
    // ActivityThread, so every source except CAMCORDER(5) throws before mState
    // is read. Always try the ordinary API first and retry exactly once after a
    // matching failure. Do not change native capture construction.
    private static final int AUDIT_BYPASS_SOURCE_ID = 5; // CAMCORDER, skipped by the audit
    private static volatile Field recordSourceField;
    private static volatile boolean recordSourceFieldResolved;
    private static final java.util.concurrent.atomic.AtomicBoolean auditBypassReported =
            new java.util.concurrent.atomic.AtomicBoolean();

    private static Field resolveRecordSourceField() {
        if (recordSourceFieldResolved) return recordSourceField;
        synchronized (PhoneAudioBridge.class) {
            if (!recordSourceFieldResolved) {
                try {
                    Field field = AudioRecord.class.getDeclaredField("mRecordSource");
                    field.setAccessible(true);
                    recordSourceField = field;
                } catch (ReflectiveOperationException | RuntimeException ignored) {
                    // Undeclared/renamed/inaccessible field: stay honest and start plainly.
                    recordSourceField = null;
                }
                recordSourceFieldResolved = true;
            }
        }
        return recordSourceField;
    }

    /** Device family whose firmware is known to contain the startRecording audit. */
    static boolean auditBypassCandidate() {
        String manufacturer = Build.MANUFACTURER;
        return manufacturer != null
                && ("HONOR".equalsIgnoreCase(manufacturer) || "HUAWEI".equalsIgnoreCase(manufacturer));
    }

    static boolean matchesCaptureAuditFailure(NullPointerException error) {
        if (!auditBypassCandidate() || error == null) return false;
        StackTraceElement[] frames = error.getStackTrace();
        // Older HONOR/HUAWEI firmware inserts vendor frames between
        // Objects.requireNonNull and AudioRecord.startRecording, and Android 17
        // libcore throws from Objects.throwNullPointerException (one frame above
        // requireNonNull). The exact two-frame check misses both cases. Require the
        // same two ingredients, but allow vendor frames in between; the workaround
        // still retries only once with the same recorder.
        int requireFrame = -1, startFrame = -1;
        for (int i = 0; i < Math.min(frames.length, 4); i++) {
            String owner = frames[i].getClassName(), method = frames[i].getMethodName();
            if (requireFrame < 0 && "java.util.Objects".equals(owner)
                    && ("requireNonNull".equals(method) || "throwNullPointerException".equals(method)))
                requireFrame = i;
            if (startFrame < 0 && "android.media.AudioRecord".equals(owner)
                    && "startRecording".equals(method)) startFrame = i;
        }
        return requireFrame >= 0 && startFrame > requireFrame;
    }

    static void startRecordingCompat(AudioRecord recorder, long started) {
        NullPointerException originalFailure;
        try {
            recorder.startRecording();
            return;
        } catch (NullPointerException error) {
            if (!matchesCaptureAuditFailure(error)
                    || recorder.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING) throw error;
            originalFailure = error;
        }
        Field field = resolveRecordSourceField();
        if (field == null) throw originalFailure;
        int original;
        try {
            original = field.getInt(recorder);
            field.setInt(recorder, AUDIT_BYPASS_SOURCE_ID);
        } catch (ReflectiveOperationException | RuntimeException error) {
            originalFailure.addSuppressed(error);
            throw originalFailure;
        }
        Throwable startupFailure = null;
        try {
            recorder.startRecording();
        } catch (RuntimeException | Error error) {
            startupFailure = error;
            throw error;
        } finally {
            try {
                field.setInt(recorder, original);
            } catch (ReflectiveOperationException | RuntimeException error) {
                // Never report READY with a mutated source. Preserve the primary failure.
                if (startupFailure != null) startupFailure.addSuppressed(error);
                else throw new IllegalStateException("capture source restore failed", error);
            }
        }
        if (recorder.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING
                && auditBypassReported.compareAndSet(false, true)) {
            Map<String, Object> fields = new LinkedHashMap<>();
            fields.put("builder", Build.MANUFACTURER + "/" + Build.DEVICE);
            fields.put("capture_source_id", original);
            fields.put("bypass_source_id", AUDIT_BYPASS_SOURCE_ID);
            fields.put("result", "ok");
            emit(started, "capture_audit_bypass", fields);
        }
    }

    private static HandsfreePermit readPermits(BridgeArguments arguments) {
        if (!"127.0.0.1".equals(arguments.listenHost()) || !"1".equals(System.getenv("AIRSIM_PRIVATE_STDIN")))
            return null;
        byte[] secret = new byte[HandsfreePermit.KEY_SIZE];
        try {
            new java.io.DataInputStream(System.in).readFully(secret);
            return new HandsfreePermit(secret);
        } catch (IOException unavailable) { return null; }
        finally { Arrays.fill(secret, (byte) 0); }
    }

    private static void serve(BridgeArguments arguments, long started, BridgeStats stats) {
        BridgeSessionGate gate = new BridgeSessionGate();
        HandsfreePermit permits = readPermits(arguments);
        int consecutiveFailures = 0;
        while (true) {
            try {
                InetAddress address = resolveListenAddress(arguments);
                try (ServerSocket server = new ServerSocket()) {
                    server.setReuseAddress(true);
                    server.bind(new InetSocketAddress(address, arguments.listenPort()), 4);
                    consecutiveFailures = 0;
                    emit(started, "bridge_listening", Map.of(
                        "listen_host", address.getHostAddress(),
                        "listen_interface", arguments.listenInterface() == null ? "explicit" : arguments.listenInterface(),
                        "listen_port", arguments.listenPort(),
                        "model", Build.MODEL,
                        "sample_rate", SAMPLE_RATE,
                        "frame_bytes", BridgeProtocol.FRAME_BYTES,
                        "result", "ok"));
                    emit(started, "audio_capabilities", AudioCapabilityProbe.inspect());
                    while (!server.isClosed()) {
                        Socket client = server.accept();
                        if (!gate.tryAcquire(client)) {
                            stats.recordRejectedClient();
                            emit(started, "client_rejected", statsFields(stats.snapshot()));
                            client.close();
                            continue;
                        }
                        Thread session = new Thread(() -> {
                            try {
                                handleClient(client, started, stats, permits);
                            } finally {
                                gate.release(client);
                            }
                        }, "airsim-phone-audio-session");
                        session.start();
                    }
                }
            } catch (IOException error) {
                consecutiveFailures++;
                long retryDelay = listenerRetryDelayMillis(consecutiveFailures);
                emit(started, "listener_restarting", Map.of(
                    "attempt", consecutiveFailures,
                    "error_class", error.getClass().getName(),
                    "error_message", safeMessage(error),
                    "retry_delay_ms", retryDelay,
                    "result", "retrying"));
                SystemClock.sleep(retryDelay);
            }
        }
    }

    private static InetAddress resolveListenAddress(BridgeArguments arguments) throws IOException {
        if (arguments.listenHost() != null) return InetAddress.getByName(arguments.listenHost());
        NetworkInterface network = NetworkInterface.getByName(arguments.listenInterface());
        if (network == null || !network.isUp() || network.isLoopback()) {
            throw new IOException("AVF interface unavailable: " + arguments.listenInterface());
        }
        Enumeration<InetAddress> addresses = network.getInetAddresses();
        while (addresses.hasMoreElements()) {
            InetAddress address = addresses.nextElement();
            if (address.getAddress().length == 4 && address.isSiteLocalAddress()) return address;
        }
        throw new IOException("AVF private IPv4 unavailable: " + arguments.listenInterface());
    }

    private static void handleClient(Socket client, long started, BridgeStats stats, HandsfreePermit permits) {
        boolean probe = false;
        try (client) {
            client.setKeepAlive(true);
            client.setTcpNoDelay(true);
            client.setSoTimeout(3_000);
            // Validate the hello before touching audio endpoints. A bare TCP
            // liveness probe (VoWLANGatewayService.portOpen) closes immediately;
            // never start AudioRecord/AudioTrack or record a session failure for it.
            var mode = BridgeProtocol.readMode(client.getInputStream(), permits, client.getPort(), SystemClock::elapsedRealtime);
            emit(started, "handsfree", Map.of("result", "off"));
            if (mode == BridgeProtocol.Mode.EARLY) streamEarlyAudio(client, started, stats);
            else if (mode == BridgeProtocol.Mode.PCM || !streamHandsfree(client, started, stats, mode))
                streamCallAudio(client, started, stats);
        } catch (BridgeProtocol.ProbeClosed closed) {
            probe = true;
        } catch (Throwable error) {
            emit(started, "session_error", error instanceof AudioStartupFailure failure
                ? failure.diagnosticFields() : Map.of(
                "error_class", error.getClass().getName(),
                "error_message", safeMessage(error),
                "result", "error"));
        } finally {
            if (!probe) emit(started, "client_closed", statsFields(stats.snapshot()));
        }
    }

    private static void streamEarlyAudio(Socket client, long started, BridgeStats stats) throws Exception {
        String phase="select_capture_route";
        try {
            AudioDeviceInfo rx=findTelephonyDevice(true);
            TelephonyDownlinkProfile input = captureProfile(rx);
            phase="create_capture";
            AudioRecord recorder=createAudioRecord(input.bufferBytes(), input.rate(), started);
            Object lifecycle=new Object();
            AtomicBoolean running=new AtomicBoolean(true);
            Runnable stop=() -> {
                if(!running.compareAndSet(true,false)) return;
                try { client.close(); } catch(IOException ignored) {}
                synchronized(lifecycle) {
                    try { if(recorder.getRecordingState()==AudioRecord.RECORDSTATE_RECORDING) recorder.stop(); }
                    catch(RuntimeException ignored) {}
                }
            };
            try (AudioEndpointLease capture = new AudioEndpointLease(() -> {
                    synchronized(lifecycle) { if(recorder.getRecordingState()==AudioRecord.RECORDSTATE_RECORDING) recorder.stop(); }
                }, () -> { synchronized(lifecycle) { recorder.release(); } })) {
                try {
                phase="bind_capture_route";
                if(!recorder.setPreferredDevice(rx)) throw new IllegalStateException("Telephony Rx rejected");
                phase="validate_capture";
                if(recorder.getState()!=AudioRecord.STATE_INITIALIZED) throw new IllegalStateException("capture unavailable");
                phase="start_capture";
                startRecordingCompat(recorder,started);
                phase="verify_capture";
                if(recorder.getRecordingState()!=AudioRecord.RECORDSTATE_RECORDING) throw new IOException("capture not recording");
                phase="send_ready";
                BridgeProtocol.writeReady(client.getOutputStream());
                stats.resetAudio();
                emit(started,"audio_profile",Map.of("profile","telephony_downlink","direction","recvonly","capture_rate",input.rate(),"capture_source","voice_downlink"));
                emit(started,"client_ready",Map.of("result","receive_only_capture","route_verified",false));
                client.setSoTimeout(0);
                Thread disconnect=new Thread(() -> {
                    try { client.getInputStream().read(); } catch(IOException ignored) {}
                    finally { stop.run(); }
                },"airsim-early-disconnect");
                disconnect.setDaemon(true); disconnect.start();
                Thread reporter=new Thread(() -> reportStats(started,stats,running,null),"airsim-early-stats");
                reporter.setDaemon(true); reporter.start();
                try { captureDownlink(recorder,true,client,stats,running,stop,true,input); }
                finally { stop.run(); reporter.interrupt(); }
                } finally { stop.run(); }
            }
        } catch (Exception | LinkageError error) { throw new AudioStartupFailure(phase,error); }
    }

    private static void streamCallAudio(Socket client, long started, BridgeStats stats)
            throws Exception {
        // Only the synchronous handshake callback mutates this phase holder.
        String[] phase = {"buffer_sizes"};
        try {
            stats.resetAudio();
            emit(started, "audio_initializing", Map.of("result", "starting"));
            boolean redmi9 = Redmi9PCMProfile.matches(Build.MANUFACTURER, Build.DEVICE, Build.HARDWARE);
            // Preserve the known 8k VOICE_DOWNLINK path, including ROMs hiding Rx metadata.
            // Only a rejected format probe can opt into a different capture rate.
            int minimum = captureBuffer(SAMPLE_RATE);
            phase[0] = "select_capture_route";
            AudioDeviceInfo fallbackRx = minimum <= 0 && !redmi9 ? findTelephonyDevice(true) : null;
            TelephonyDownlinkProfile input = minimum > 0
                    ? new TelephonyDownlinkProfile(SAMPLE_RATE, minimum) : captureProfile(fallbackRx);
            phase[0] = "create_capture";
            AudioRecord recorder = createAudioRecord(input.bufferBytes(), input.rate(), started);
            try (AudioEndpointLease capture = new AudioEndpointLease(() -> {
                    if (recorder.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING) recorder.stop();
                }, recorder::release)) {
                if (redmi9 || fallbackRx != null) {
                    phase[0] = "select_capture_route";
                    AudioDeviceInfo rx = redmi9 ? findTelephonyDevice(true) : fallbackRx;
                    if (rx == null || (redmi9 && !Redmi9PCMProfile.supports(rx.getSampleRates(), rx.getChannelCounts(), rx.getEncodings(), 8000, 1))) {
                        throw new IllegalStateException("Redmi 9 Telephony Rx 8k mono PCM16 unavailable");
                    }
                    phase[0] = "bind_capture_route";
                    if (!recorder.setPreferredDevice(rx)) throw new IllegalStateException("Telephony Rx route rejected");
                }
                phase[0] = "create_attributes";
                AudioAttributes.Builder attributeBuilder = playbackAttributes();
                phase[0] = "select_uplink_route";
                var target = playbackTarget(attributeBuilder);
                PlaybackRoute playbackRoute = target.route();
                if (playbackRoute == PlaybackRoute.UNSUPPORTED) {
                    throw new IllegalStateException(
                        "neither Samsung VOICE_TX nor Android Telephony Tx is available");
                }
                phase[0] = "select_playback_format";
                PCMPlaybackProfile selected = selectPlayback(target.sink(), redmi9);
                phase[0] = "create_playback";
                PlaybackEndpoint endpoint = openPlayback(attributeBuilder.build(), selected, redmi9);
                final PCMPlaybackProfile profile = endpoint.profile();
                final AudioTrack track = endpoint.track();
                try (AudioEndpointLease playback = new AudioEndpointLease(() -> {
                        if (track.getPlayState() == AudioTrack.PLAYSTATE_PLAYING) track.stop();
                    }, track::release)) {
                    phase[0] = "bind_uplink_route";
                    if (!target.bind(track)) {
                        throw new IllegalStateException("Android Telephony Tx route was rejected");
                    }
                    phase[0] = "validate_capture";
                    if (recorder.getState() != AudioRecord.STATE_INITIALIZED) {
                        throw new IllegalStateException("VOICE_DOWNLINK AudioRecord initialization failed");
                    }
                    phase[0] = "validate_playback";
                    if (track.getState() != AudioTrack.STATE_INITIALIZED) {
                        throw new IllegalStateException("VOICE_TX AudioTrack initialization failed");
                    }
                    emit(started, "audio_initialized", Map.of(
                        "audio_session_id", recorder.getAudioSessionId(),
                        "capture_source", "voice_downlink",
                        "playback_route", playbackRoute.name().toLowerCase(),
                        "record_buffer_bytes", input.bufferBytes(),
                        "track_buffer_bytes", profile.bufferBytes(),
                        "result", "ok"));
                    emit(started, "audio_profile", Map.of("profile", redmi9 ? "redmi9_mtk_experimental" : profile.converted() ? "adaptive_tx" : "standard",
                        "wire_rate", SAMPLE_RATE, "capture_source", "voice_downlink", "capture_rate", input.rate(),
                        "playback_rate", profile.rate(), "playback_channels", profile.channels()));

                    // The hello was validated before any audio endpoint was created.
                    // Start the real endpoints, then send READY; a successful TCP
                    // handshake alone is not evidence of usable call audio.
                    phase[0] = "start_capture";
                    startRecordingCompat(recorder, started);
                    phase[0] = "start_playback";
                    track.play();
                    phase[0] = "verify_capture";
                    if (recorder.getRecordingState() != AudioRecord.RECORDSTATE_RECORDING) {
                        throw new IOException("VOICE_DOWNLINK AudioRecord did not start");
                    }
                    phase[0] = "send_ready";
                    BridgeProtocol.writeReady(client.getOutputStream());
                    emit(started, "client_ready", Map.of("result", "audio_initialized", "route_verified", false));

                    phase[0] = "stream_audio";
                    pump(client, started, stats, recorder, track, playbackRoute, input, profile,
                            redmi9 || fallbackRx != null, redmi9 || profile.converted());
                }
            }
        } catch (Exception | LinkageError error) {
            throw new AudioStartupFailure(phase[0], error);
        }
    }

    private static void pump(Socket client, long started, BridgeStats stats,
            AudioRecord recorder, AudioTrack track, PlaybackRoute playbackRoute,
            TelephonyDownlinkProfile input, PCMPlaybackProfile profile,
            boolean strictRx, boolean strictTx) throws InterruptedException {
        AtomicBoolean running = new AtomicBoolean(true);
        Runnable stop = () -> {
            if (running.compareAndSet(true, false)) {
                try {
                    client.close();
                } catch (IOException ignored) {
                }
            }
        };
        Thread downlink = new Thread(
            () -> captureDownlink(recorder, strictRx, client, stats, running, stop, false, input),
            "airsim-phone-downlink");
        Thread uplink = new Thread(
            () -> playUplink(track, playbackRoute, strictTx, profile, client, started, stats, running, stop),
            "airsim-phone-uplink");
        Thread reporter = new Thread(
            () -> reportStats(started, stats, running, strictRx ? null : recorder),
            "airsim-phone-stats");
        downlink.start();
        uplink.start();
        reporter.start();
        downlink.join();
        uplink.join();
        running.set(false);
        reporter.interrupt();
        reporter.join();
    }

    private static boolean streamHandsfree(Socket client, long started, BridgeStats stats,
            BridgeProtocol.Mode mode) throws Exception {
        try (var session = VirtualHandsfree.open(mode)) {
            emit(started, "handsfree", Map.of("result", session.result()));
            if (!session.ready()) {
                if ("ended".equals(session.result()) || "interrupted".equals(session.result()))
                    throw new IOException("carrier call no longer available");
                return false;
            }
            stats.resetAudio();
            String name = mode == BridgeProtocol.Mode.HANDSFREE_MIXED
                    ? "redirect_rx_standard_tx" : "call_redirect";
            PlaybackRoute route = session.route();
            var profile = session.profile();
            emit(started, "audio_initialized", Map.of("result", "ok", "playback_route", route.name().toLowerCase(java.util.Locale.ROOT)));
            emit(started, "audio_profile", Map.of("profile", name, "capture_rate", SAMPLE_RATE,
                    "playback_rate", profile.rate(), "playback_channels", profile.channels()));
            BridgeProtocol.writeReady(client.getOutputStream());
            emit(started, "client_ready", Map.of("result", "audio_initialized", "route_verified", false));
            pump(client, started, stats, session.record(), session.track(), route,
                    new TelephonyDownlinkProfile(SAMPLE_RATE, BridgeProtocol.FRAME_BYTES),
                    profile, true, true);
            return true;
        }
    }

    private static void captureDownlink(AudioRecord recorder, boolean strictTelephony, Socket client,
            BridgeStats stats, AtomicBoolean running, Runnable stop, boolean awaitAudibleFrame,
            TelephonyDownlinkProfile input) {
        byte[] frame = new byte[BridgeProtocol.FRAME_BYTES];
        byte[] raw = input.factor() == 1 ? frame : new byte[frame.length * input.factor()];
        PCMDownlinkConverter converter = input.factor() == 1 ? null : new PCMDownlinkConverter(input.factor());
        long nextRouteProbe = 0;
        try {
            OutputStream output = client.getOutputStream();
            while (running.get()) {
                int count = recorder.read(raw, 0, raw.length, AudioRecord.READ_BLOCKING);
                if (count < 0) {
                    throw new IOException("AudioRecord read failed: " + count);
                }
                int evenCount = converter == null ? count & ~1 : converter.convert(raw, count, frame);
                if (evenCount == 0) {
                    continue;
                }
                if (strictTelephony && SystemClock.elapsedRealtime() >= nextRouteProbe) {
                    nextRouteProbe = SystemClock.elapsedRealtime() + 1000;
                    if (!observeCaptureRoute(recorder))
                        throw new IOException("capture is not routed to Telephony Rx");
                }
                if (awaitAudibleFrame) {
                    if (!hasSignal(frame, evenCount)) continue;
                    awaitAudibleFrame = false;
                    emit(0, "early_media_signal_observed", Map.of("direction", "recvonly"));
                }
                if (!running.get()) break;
                output.write(frame, 0, evenCount);
                stats.recordDownlink(frame, evenCount);
            }
        } catch (Throwable error) {
            if (running.get()) {
                emit(0, "downlink_error", Map.of(
                    "error_class", error.getClass().getName(),
                    "error_message", safeMessage(error)));
            }
        } finally {
            Arrays.fill(frame, (byte) 0);
            if (converter != null) {
                Arrays.fill(raw, (byte) 0);
                converter.clear();
            }
            stop.run();
        }
    }

    static boolean hasSignal(byte[] frame, int count) {
        for (int i=0;i+1<count;i+=2) {
            int sample=(short)((frame[i]&255)|(frame[i+1]<<8));
            if(sample>1 || sample<-1) return true;
        }
        return false;
    }

    private static PCMPlaybackProfile selectPlayback(AudioDeviceInfo tx, boolean redmi9) {
        if (tx != null) {
            try {
                return PCMPlaybackProfile.select(redmi9, tx.getSampleRates(), tx.getChannelCounts(),
                        tx.getEncodings(), PhoneAudioBridge::playbackBuffer);
            } catch (UnsupportedOperationException | LinkageError unavailable) {
                if (redmi9) throw unavailable;
            }
        }
        return PCMPlaybackProfile.required(SAMPLE_RATE, 1, PhoneAudioBridge::playbackBuffer);
    }

    private static int playbackBuffer(int rate, int channels) {
        return AudioTrack.getMinBufferSize(rate,
                channels == 2 ? AudioFormat.CHANNEL_OUT_STEREO : CHANNEL_OUT, ENCODING);
    }

    record PlaybackTarget(PlaybackRoute route, AudioDeviceInfo sink) {
        boolean bind(AudioTrack track) {
            return route == PlaybackRoute.SAMSUNG_TAG
                    || (route == PlaybackRoute.TELEPHONY_DEVICE && track.setPreferredDevice(sink));
        }

        boolean accepts(AudioDeviceInfo routed) {
            // Android can withhold the route until the first write. The pump
            // continues to check for route changes during playback.
            return routed == null || (routed.isSink() && routed.getType() == AudioDeviceInfo.TYPE_TELEPHONY
                    && (sink == null || routed.getId() == sink.getId()));
        }
    }

    static AudioAttributes.Builder playbackAttributes() {
        return new AudioAttributes.Builder().setUsage(playbackUsage())
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH);
    }

    static PlaybackTarget playbackTarget(AudioAttributes.Builder attributes) {
        boolean tagged = tryAddSamsungVoiceTxTag(attributes);
        var sink = tagged ? null : findTelephonyTxDevice();
        return new PlaybackTarget(playbackRoute(tagged, sink != null), sink);
    }

    record PlaybackEndpoint(AudioTrack track, PCMPlaybackProfile profile) {}

    static PlaybackEndpoint compatibleUplink(AudioAttributes.Builder attributes, PlaybackTarget target) {
        boolean redmi9 = Redmi9PCMProfile.matches(Build.MANUFACTURER, Build.DEVICE, Build.HARDWARE);
        return openPlayback(attributes.build(), selectPlayback(target.sink(), redmi9), redmi9);
    }

    private static PlaybackEndpoint openPlayback(AudioAttributes attributes, PCMPlaybackProfile selected, boolean redmi9) {
        try {
            return new PlaybackEndpoint(createPlayback(attributes, selected), selected);
        } catch (IllegalArgumentException | UnsupportedOperationException unsupported) {
            // Retry format rejection before READY, never a permission or route failure.
            if (!selected.converted() || redmi9) throw unsupported;
            var fallback = PCMPlaybackProfile.required(SAMPLE_RATE, 1, PhoneAudioBridge::playbackBuffer);
            return new PlaybackEndpoint(createPlayback(attributes, fallback), fallback);
        }
    }

    private static AudioTrack createPlayback(AudioAttributes attributes, PCMPlaybackProfile profile) {
        AudioTrack.Builder builder = new AudioTrack.Builder()
                .setAudioAttributes(attributes)
                .setAudioFormat(new AudioFormat.Builder().setEncoding(ENCODING)
                        .setSampleRate(profile.rate())
                        .setChannelMask(profile.channels() == 2 ? AudioFormat.CHANNEL_OUT_STEREO : CHANNEL_OUT)
                        .build())
                .setBufferSizeInBytes(profile.bufferBytes())
                .setTransferMode(AudioTrack.MODE_STREAM);
        // Unlike AudioRecord (31), AudioTrack.Builder.setContext is public from API 34.
        if (Build.VERSION.SDK_INT >= 34) {
            android.content.Context owner = VirtualHandsfree.playbackContext();
            if (owner != null) builder.setContext(owner);
        }
        return builder.build();
    }

    private static void playUplink(
            AudioTrack track,
            PlaybackRoute playbackRoute,
            boolean strictTelephony,
            PCMPlaybackProfile profile,
            Socket client,
            long started,
            BridgeStats stats,
            AtomicBoolean running,
            Runnable stop) {
        byte[] frame = new byte[BridgeProtocol.FRAME_BYTES];
        byte[] nativeFrame = profile.converted() ? new byte[profile.frameBytes()] : frame;
        PCMPlaybackConverter converter = profile.converted() ? new PCMPlaybackConverter(profile) : null;
        long firstPlaybackAt = 0;
        // A vendor tag is a routing request, not proof of the route actually used.
        // Hidden Samsung routes may remain unverified: report that honestly,
        // without destroying a working downlink or falling back to the loudspeaker.
        boolean routeVerified = false;
        boolean routeWarningEmitted = false;
        int observedRouteID = -1;
        int observedRouteType = -1;
        try {
            client.setSoTimeout(250);
            InputStream input = client.getInputStream();
            while (running.get()) {
                int count;
                try {
                    count = readFrame(input, frame);
                } catch (SocketTimeoutException timeout) {
                    if (!routeWarningEmitted && voiceTxRouteTimedOut(
                            routeVerified, firstPlaybackAt, SystemClock.elapsedRealtime())) {
                        routeWarningEmitted = true;
                        emit(started, "voice_tx_route_unverified", Map.of(
                                "playback_route", playbackRoute.name().toLowerCase(),
                                "result", "degraded"));
                    }
                    continue;
                }
                if (count < 0) {
                    return;
                }
                AudioDeviceInfo beforeWrite = strictTelephony ? track.getRoutedDevice() : null;
                if (beforeWrite != null && beforeWrite.getType() != AudioDeviceInfo.TYPE_TELEPHONY)
                    throw new IOException("playback is not routed to Telephony Tx");
                int nativeCount = converter == null ? count : converter.convert(frame, count, nativeFrame);
                if (!writeTrackFrame(track, nativeFrame, nativeCount, running)) return;
                stats.recordUplink(frame, count);
                if (firstPlaybackAt == 0) {
                    firstPlaybackAt = SystemClock.elapsedRealtime();
                }
                AudioDeviceInfo routed = track.getRoutedDevice();
                int routedID = routed == null ? -1 : routed.getId();
                int routedType = routed == null ? -1 : routed.getType();
                if (routedID != observedRouteID || routedType != observedRouteType) {
                    observedRouteID = routedID;
                    observedRouteType = routedType;
                    // A route may change mid-call. Old verification is not evidence
                    // for the new destination, even while PCM bytes still advance.
                    routeVerified = false;
                    emit(started, "voice_tx_route_observed", Map.of(
                        "playback_route", playbackRoute.name().toLowerCase(),
                        "device_id", routedID,
                        "device_type", routedType,
                        "telephony_sink", routedType == AudioDeviceInfo.TYPE_TELEPHONY,
                        "route_kind", routed == null ? "unknown" : routedType == AudioDeviceInfo.TYPE_TELEPHONY ? "telephony" : "other",
                        "result", "observed"));
                }
                if (strictTelephony && routed != null && routedType != AudioDeviceInfo.TYPE_TELEPHONY)
                    throw new IOException("playback changed away from Telephony Tx");
                if (!routeVerified && routed != null
                        && routed.getType() == AudioDeviceInfo.TYPE_TELEPHONY) {
                    routeVerified = true;
                    emit(started, "voice_tx_route_verified", Map.of(
                        "device_id", routed.getId(),
                        "device_type", routed.getType(),
                        "result", "ok"));
                }
                if (!routeWarningEmitted && voiceTxRouteTimedOut(
                        routeVerified, firstPlaybackAt, SystemClock.elapsedRealtime())) {
                    // Do not tear down capture/downlink just because an OEM does not
                    // report its hidden telephony sink. Keep the call alive and expose
                    // the degraded route through diagnostics.
                    routeWarningEmitted = true;
                    emit(started, "voice_tx_route_unverified", Map.of(
                            "playback_route", playbackRoute.name().toLowerCase(),
                            "result", "degraded"));
                }
            }
        } catch (InterruptedException cancelled) {
            Thread.currentThread().interrupt();
        } catch (TimeoutException stalled) {
            if (running.get()) {
                emit(started, "uplink_error", Map.of(
                    "error_phase", "write_playback",
                    "error_code", "playback_write_stalled",
                    "error_class", stalled.getClass().getName(),
                    "error_message", safeMessage(stalled)));
            }
        } catch (Throwable error) {
            if (running.get()) {
                emit(started, "uplink_error", Map.of(
                    "error_class", error.getClass().getName(),
                    "error_message", safeMessage(error)));
            }
        } finally {
            Arrays.fill(frame, (byte) 0);
            Arrays.fill(nativeFrame, (byte) 0);
            stop.run();
        }
    }

    private static int readFrame(InputStream input, byte[] frame) throws IOException {
        int offset = 0;
        while (offset < frame.length) {
            int count = input.read(frame, offset, frame.length - offset);
            if (count < 0) {
                return offset == 0 ? -1 : offset;
            }
            if (count > 0) {
                offset += count;
            }
        }
        return offset;
    }

    static boolean writeTrackFrame(AudioTrack track, byte[] frame, int count, AtomicBoolean running)
            throws IOException, InterruptedException, TimeoutException {
        int offset = 0;
        int zeroWrites = 0;
        while (offset < count) {
            if (!running.get() || Thread.currentThread().isInterrupted()) return false;
            int written = track.write(frame, offset, count - offset, AudioTrack.WRITE_BLOCKING);
            if (written < 0) {
                throw new IOException("AudioTrack write failed: " + written);
            }
            if (written == 0) {
                // A stalled OEM track can return zero even for WRITE_BLOCKING. Let the
                // media owner reconnect this PCM session instead of spinning forever.
                if (++zeroWrites > MAX_ZERO_WRITE_RETRIES) {
                    throw new TimeoutException("AudioTrack write made no progress");
                }
                Thread.sleep(ZERO_WRITE_RETRY_MS);
                continue;
            }
            zeroWrites = 0;
            offset += written;
        }
        return true;
    }

    private static boolean tryAddSamsungVoiceTxTag(AudioAttributes.Builder builder) {
        try {
            Method addTag = AudioAttributes.Builder.class.getMethod(
                "semAddAudioTag", String.class);
            for (String tag : playbackTags()) {
                addTag.invoke(builder, tag);
            }
            return true;
        } catch (NoSuchMethodException | IllegalAccessException
                | InvocationTargetException error) {
            return false;
        }
    }

    private static AudioDeviceInfo findTelephonyTxDevice() {
        return findTelephonyDevice(false);
    }

    private static AudioDeviceInfo findTelephonyDevice(boolean input) {
        try {
            Method getDevices = AudioManager.class.getMethod("getDevicesStatic", int.class);
            AudioDeviceInfo[] devices = (AudioDeviceInfo[]) getDevices.invoke(
                null, input ? AudioManager.GET_DEVICES_INPUTS : AudioManager.GET_DEVICES_OUTPUTS);
            for (AudioDeviceInfo device : devices) {
                if ((input ? device.isSource() : device.isSink()) && device.getType() == AudioDeviceInfo.TYPE_TELEPHONY) {
                    return device;
                }
            }
        } catch (NoSuchMethodException | IllegalAccessException
                | InvocationTargetException | ClassCastException error) {
            // A denied/unavailable OEM query is not evidence of an empty device list.
            // Keep its cause so diagnostics can distinguish permissions from no Tx sink.
            throw new IllegalStateException("Android Telephony Tx device query failed", error);
        }
        return null;
    }

    private static boolean observeCaptureRoute(AudioRecord recorder) {
        String route = "unknown", silenced = "unknown";
        try {
            AudioDeviceInfo device = recorder.getRoutedDevice();
            route = device == null ? "unknown" : device.isSource() && device.getType() == AudioDeviceInfo.TYPE_TELEPHONY
                    ? "telephony" : "other";
            android.media.AudioRecordingConfiguration config = recorder.getActiveRecordingConfiguration();
            if (config != null) silenced = config.isClientSilenced() ? "yes" : "no";
        } catch (RuntimeException | LinkageError ignored) { /* An unavailable observation is inconclusive. */ }
        emit(0, "capture_route_observed", Map.of("capture_route", route, "capture_silenced", silenced));
        return !route.equals("other") && !silenced.equals("yes");
    }

    private static void reportStats(long started, BridgeStats stats, AtomicBoolean running, AudioRecord monitor) {
        while (running.get()) {
            try {
                Thread.sleep(1000);
            } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
                return;
            }
            if (running.get()) {
                emit(started, "pcm_stats", statsFields(stats.snapshot()));
                // Keep optional OEM metadata queries off the PCM streaming thread.
                if (monitor != null && Build.VERSION.SDK_INT >= 29) observeCaptureRoute(monitor);
            }
        }
    }

    private static Map<String, Object> statsFields(BridgeStats.Snapshot snapshot) {
        Map<String, Object> fields = new LinkedHashMap<>();
        fields.put("downlink_bytes", snapshot.downlinkBytes());
        fields.put("downlink_frames", snapshot.downlinkFrames());
        fields.put("downlink_peak", snapshot.downlinkPeak());
        // Nonzero samples are diagnostic evidence, not proof of intelligibility
        // or of acoustic silence on the Android handset.
        fields.put("downlink_signal", snapshot.downlinkSignal());
        fields.put("uplink_bytes", snapshot.uplinkBytes());
        fields.put("uplink_frames", snapshot.uplinkFrames());
        fields.put("uplink_peak", snapshot.uplinkPeak());
        fields.put("rejected_clients", snapshot.rejectedClients());
        return fields;
    }

    private static synchronized void emit(
            long started,
            String event,
            Map<String, ?> extra) {
        Map<String, Object> fields = new TreeMap<>();
        fields.put("component", "android_audio_bridge");
        fields.put("elapsed_ms", started == 0 ? 0 : SystemClock.elapsedRealtime() - started);
        fields.put("event", event);
        fields.put("pid", Process.myPid());
        fields.put("protocol", "airsimpcm1");
        fields.put("sdk", Build.VERSION.SDK_INT);
        fields.put("uid", Process.myUid());
        fields.putAll(extra);
        System.out.println(json(fields));
    }

    private static String json(Map<String, ?> fields) {
        StringBuilder output = new StringBuilder("{");
        boolean first = true;
        for (Map.Entry<String, ?> entry : fields.entrySet()) {
            if (!first) {
                output.append(',');
            }
            first = false;
            output.append('"').append(escape(entry.getKey())).append("\":");
            Object value = entry.getValue();
            if (value == null) {
                output.append("null");
            } else if (value instanceof Number || value instanceof Boolean) {
                output.append(value);
            } else {
                output.append('"').append(escape(String.valueOf(value))).append('"');
            }
        }
        return output.append('}').toString();
    }

    private static String escape(String value) {
        return value.replace("\\", "\\\\")
            .replace("\"", "\\\"")
            .replace("\n", "\\n")
            .replace("\r", "\\r")
            .replace("\t", "\\t");
    }

    private static String safeMessage(Throwable error) {
        String message = error.getMessage();
        return message == null ? "" : message.replace('\n', ' ').replace('\r', ' ');
    }
}
