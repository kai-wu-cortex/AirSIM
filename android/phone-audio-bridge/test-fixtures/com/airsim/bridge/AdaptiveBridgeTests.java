package com.airsim.bridge;

import android.media.AudioAttributes;
import android.media.AudioManager;
import android.media.AudioRecord;
import java.io.DataInputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;
import android.media.AudioTrack;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.util.List;
import java.util.concurrent.atomic.AtomicBoolean;

import static com.airsim.bridge.AudioRoutePlan.Tx.*;

/** Same tests run against the actual bridge and fake Android endpoints. */
public final class AdaptiveBridgeTests {
    static void check(boolean condition, String message) {
        if (!condition) throw new AssertionError(message);
    }
    public static void main(String[] args) throws Exception {
        var normal = AudioRoutePlan.decode(0);
        check(normal.order(true, true, false).equals(List.of(SAMSUNG, DEVICE, NATIVE, INCALL)), "known routes first");
        check(normal.order(false, false, false).isEmpty(), "no media or mic fallback");
        check(normal.order(true, true, true).equals(List.of(DEVICE)), "Redmi 9 stays pinned");
        var known = AudioRoutePlan.decode(AudioRoutePlan.encode(NATIVE, 16000, false));
        check(known.order(true, true, false).get(0) == NATIVE && known.pinnedRate() == 16000, "ROM preference");
        check(known.order(true, false, false).equals(List.of(SAMSUNG)), "missing device cannot be restored");
        var avoid = AudioRoutePlan.decode(AudioRoutePlan.encode(DEVICE, 0, true));
        check(avoid.order(false, true, false).equals(List.of(NATIVE, INCALL, DEVICE)), "penalty is not permanent exclusion");
        check(AudioRoutePlan.decode(255).equals(normal), "reject corrupted hints");
        try {
            BridgeProtocol.readMode(new ByteArrayInputStream("AIRSIMAD01\n".getBytes()), null, 0, () -> 0L);
            throw new AssertionError("adaptation without local permit");
        } catch (IllegalArgumentException expected) {}
        check(BridgeProtocol.Mode.ADAPTIVE != BridgeProtocol.Mode.HANDSFREE, "redirect remains opt-in");
        AudioManager.denyQuery = false;
        AudioManager.exposeTx = true;
        AudioAttributes.samsungTag = true;
        var running = new AtomicBoolean(true);
        byte[] frame = new byte[320];
        frame[0] = 3;
        try (var routes = AdaptivePlayback.open(normal, false, 0, 0)) {
            check(routes.current() == SAMSUNG, "vendor preferred");
            AudioTrack.wrongRoute = true;
            for (int i = 0; i < 3; i++) check(!routes.write(frame, running), "no wrong-route or partial replay");
            check(routes.current() == DEVICE && AudioTrack.received == null, "exhaustion migrates before next frame");
            AudioTrack.wrongRoute = false;
            check(routes.write(frame, running) && AudioTrack.received.length == 3840, "new converter owns next frame");
            running.set(false);
            check(!routes.write(frame, running), "stopped call cannot recover");
        }
        check(AudioTrack.live == 0, "no leaked tracks");
        AudioAttributes.samsungTag = false;
        running.set(true);
        var lastChoice = AudioRoutePlan.decode(AudioRoutePlan.encode(INCALL, 0, false));
        AudioTrack.hiddenRoute = true;
        AudioTrack.received = null;
        try (var routes = AdaptivePlayback.open(lastChoice, false, 0, 0)) {
            check(routes.current() == DEVICE, "hidden media route cannot receive microphone data");
            check(AudioTrack.received != null && !PhoneAudioBridge.hasSignal(AudioTrack.received, AudioTrack.received.length),
                    "media route may only be primed with silence");
        }
        AudioTrack.hiddenRoute = false;
        try (var routes = AdaptivePlayback.open(lastChoice, false, 0, 0)) {
            check(routes.current() == INCALL && routes.write(frame, running), "verified fallback path");
            AudioTrack.received = null;
            AudioTrack.hiddenRoute = true;
            check(!routes.write(frame, running) && AudioTrack.received == null, "stop on invisible media route");
        }
        AudioTrack.hiddenRoute = false;
        AudioTrack.denied = new SecurityException("denied");
        try (var unexpected = AdaptivePlayback.open(normal, false, 0, 0)) {
            throw new AssertionError("permission rejection not propagated");
        } catch (SecurityException expected) { } finally { AudioTrack.denied = null; }
        AudioTrack.rejectNativeBuild = true;
        try (var routes = AdaptivePlayback.open(normal, false, 0, 0)) {
            check(routes.current() == NATIVE && routes.profile().rate() == 8000, "native profile rejected, framework fallback");
        } finally { AudioTrack.rejectNativeBuild = false; }
        AudioManager.exposeTx = false;
        try { expectStartupFailure("telephony_tx_unavailable"); }
        finally { AudioManager.exposeTx = true; }
        AudioTrack.rejectSink = true;
        expectStartupFailure("telephony_tx_rejected");
        try (var unexpected = AdaptivePlayback.open(normal, false, 0, 0)) {
            throw new AssertionError("all rejected sinks accepted");
        } catch (IOException expected) { } finally { AudioTrack.rejectSink = false; }
        check(AudioTrack.live == 0, "all rejected probes released");
        AudioManager.exposeRx = true;
        AudioRecord.reject8k = true;
        try (var input = AdaptiveCapture.open(normal, false, 0)) {
            check(input.pinnedRate() == 16000 && AudioRecord.requestedSource == 3, "pinned voice-only alternate capture");
        }
        AudioRecord.reject8k = false;
        try (var input = AdaptiveCapture.open(known, false, 0)) {
            check(input.pinnedRate() == 16000, "remembered pin before 8k");
        }
        AudioRecord.rejectPreferred = true;
        try (var input = AdaptiveCapture.open(known, false, 0)) {
            check(input.pinnedRate() == 0, "rejected pin recovers on framework VOICE_DOWNLINK");
        }
        try (var unexpected = AdaptiveCapture.open(known, true, 0)) {
            throw new AssertionError("Redmi 9 must not silently relax pinned Rx");
        } catch (IOException expected) {}
        AudioRecord.rejectPreferred = false;
        check(AudioRecord.live == 0, "no leaked recorders");
        exchange();
        System.out.println("AdaptiveBridgeTests passed");
    }

    private static void expectStartupFailure(String code) throws Exception {
        var stream = PhoneAudioBridge.class.getDeclaredMethod("streamAdaptive", Socket.class,
                long.class, BridgeStats.class, AudioRoutePlan.class);
        stream.setAccessible(true);
        try (var client = new Socket()) {
            stream.invoke(null, client, 0L, new BridgeStats(), AudioRoutePlan.decode(0));
            throw new AssertionError("unexpected startup with unusable Tx");
        } catch (java.lang.reflect.InvocationTargetException expected) {
            if (!(expected.getCause() instanceof AudioStartupFailure failure)) throw expected;
            var fields = failure.diagnosticFields();
            check(code.equals(fields.get("error_code")), "expected " + code + ", got " + fields.get("error_code"));
            check(AudioTrack.live == 0 && AudioRecord.live == 0, "cleanup on " + code);
        }
    }

    private static void exchange() throws Exception {
        var handle = PhoneAudioBridge.class.getDeclaredMethod("handleClient", Socket.class,
                long.class, BridgeStats.class, HandsfreePermit.class);
        handle.setAccessible(true);
        byte[] key = new byte[32];
        var stats = new BridgeStats();
        try (var listener = new ServerSocket(0, 1, InetAddress.getLoopbackAddress());
             var client = new Socket(listener.getInetAddress(), listener.getLocalPort());
             var server = listener.accept()) {
            client.setSoTimeout(2000);
            var task = new FutureTask<Void>(() -> {
                handle.invoke(null, server, 0L, stats, new HandsfreePermit(key));
                return null;
            });
            new Thread(task).start();
            var output = client.getOutputStream();
            output.write("AIRSIMAD01\n".getBytes(java.nio.charset.StandardCharsets.US_ASCII));
            output.write(new HandsfreePermit(key).issue(client.getLocalPort(), 1000));
            output.write(AudioRoutePlan.encode(DEVICE, 16000, false));
            var input = new DataInputStream(client.getInputStream());
            byte[] ready = new byte[BridgeProtocol.SERVER_READY.length];
            input.readFully(ready);
            check(java.util.Arrays.equals(ready, BridgeProtocol.SERVER_READY), "one READY");
            byte[] frame = new byte[320];
            input.readFully(frame);
            check(frame[160] == 64 && AudioRecord.requestedRate == 16000, "downlink resampled");
            output.write(frame);
            client.shutdownOutput();
            task.get(2, TimeUnit.SECONDS);
            check(stats.snapshot().uplinkFrames() == 1 && AudioTrack.received.length == 3840, "hint consumed separately, real PCM frame forwarded");
        }
        check(AudioTrack.live == 0 && AudioRecord.live == 0, "all endpoints released after session");
    }
}
