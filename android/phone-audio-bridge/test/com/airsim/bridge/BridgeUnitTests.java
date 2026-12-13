package com.airsim.bridge;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.lang.reflect.Field;
import java.nio.charset.StandardCharsets;

public final class BridgeUnitTests {
    private static int checks;

    private BridgeUnitTests() {}

    public static void main(String[] args) throws Exception {
        testArguments();
        testArgumentFailures();
        testHandshake();
        testReadyRequiresSuccessfulAudioStartup();
        testEndpointCleanupPreservesStartupFailure();
        testStartupFailureExportsOnlyStableEvidence();
        testStats();
        testNewSessionCannotReuseOldAudioEvidence();
        testSessionGate();
        testSamsungAudioContract();
        testCaptureAttributionPackages();
        testListenerRecoveryPolicy();
        testVoiceTxRouteTimeoutPolicy();
        testCapabilityFormats();
        testPlaybackProfiles();
        testDownlinkProfiles();
        System.out.println("PASS BridgeUnitTests checks=" + checks);
    }

    private static void testDownlinkProfiles() {
        for (int factor : new int[]{2,3,4,6}) {
            int rate = 8000 * factor;
            var p = TelephonyDownlinkProfile.select(new int[]{rate}, new int[]{1}, new int[]{2}, r -> 320);
            check(p.factor()==factor && p.bufferBytes()==3200*factor, "capture sample duration");
            byte[] source = new byte[320*factor];
            byte[] wire = new byte[320];
            var converter = new PCMDownlinkConverter(factor);
            for (int hz : new int[]{1000,6000}) {
                converter.clear();
                for (int i=0;i<source.length/2;i++) {
                    int value = (int)(16000*Math.sin(2*Math.PI*hz*i/rate));
                    source[2*i] = (byte)value; source[2*i+1] = (byte)(value>>8);
                }
                check(converter.convert(source,source.length,wire)==320, "downlink wire frame size");
                int peak = 0;
                for (int i=64;i<wire.length;i+=2)
                    peak = Math.max(peak, Math.abs((short)((wire[i]&255)|(wire[i+1]<<8))));
                check(hz==1000 ? peak>14000 : peak<200, "passband/alias rejection at "+rate);
                converter.clear();
                var packets = new ByteArrayOutputStream();
                byte[] scratch = new byte[2];
                for (int i=0;i<source.length;i+=2)
                    packets.write(scratch,0,converter.convert(new byte[]{source[i],source[i+1]},2,scratch));
                check(java.util.Arrays.equals(wire,packets.toByteArray()), "split capture reads");
            }
        }
        try {
            TelephonyDownlinkProfile.select(new int[]{16000},new int[]{2},new int[]{2},r->320);
            throw new AssertionError("stereo-only capture must not be guessed as mono");
        } catch (IllegalStateException expected) { checks++; }
    }

    private static void testPlaybackProfiles() {
        int[] pcm16 = {2};
        var preferred = PCMPlaybackProfile.select(false, new int[]{48000,8000}, new int[]{2,1}, pcm16, (r,c)->320);
        check(!preferred.converted() && preferred.bufferBytes() == 3200, "8k native regression");
        var fallback = PCMPlaybackProfile.select(false, null, new int[0], null, (r,c)->5600);
        check(!fallback.converted() && fallback.bufferBytes()==5600, "incomplete OEM declaration");
        var selected = PCMPlaybackProfile.select(false, new int[]{8000,16000,48000}, new int[]{1,2}, pcm16,
                (r,c)-> r==16000 && c==2 ? 640 : -2);
        check(selected.rate()==16000 && selected.channels()==2, "invalid buffer must skip candidate");
        try {
            PCMPlaybackProfile.select(false, new int[]{48000}, new int[]{2}, pcm16, (r,c)->-1);
            throw new AssertionError("invalid buffers accepted");
        } catch (IllegalStateException expected) { checks++; }
        byte[] input = new byte[320];
        new java.util.Random(153).nextBytes(input);
        for (int rate : new int[]{8000,16000,24000,32000,44100,48000}) {
            for (int channels : new int[]{1,2}) {
                var p = PCMPlaybackProfile.select(false, new int[]{rate}, new int[]{channels}, pcm16, (r,c)->320);
                byte[] frame = new byte[rate / 50 * channels * 2];
                check(p.frameBytes()==frame.length, "20ms duration");
                check(new PCMPlaybackConverter(p).convert(input,input.length,frame)==frame.length, "sample count");
                var streaming = new PCMPlaybackConverter(p);
                var chunks = new ByteArrayOutputStream();
                byte[] scratch = new byte[24];
                for (int i=0;i<input.length;i+=2)
                    chunks.write(scratch,0,streaming.convert(new byte[]{input[i],input[i+1]},2,scratch));
                check(java.util.Arrays.equals(frame,chunks.toByteArray()), "phase at packet boundaries");
                if (!p.converted()) check(java.util.Arrays.equals(frame,input), "unity conversion");
            }
        }
    }

    private static void testCapabilityFormats() {
        check(AudioCapabilityProbe.format(new int[]{8000, 48000}, new int[]{1, 2}, new int[]{2}).equals("native"),
            "8 kHz mono PCM16 compatibility lost");
        check(AudioCapabilityProbe.format(new int[]{44100, 48000}, new int[]{2}, new int[]{2}).equals("conversion"),
            "Redmi 9 declared transmit format requires conversion verification");
        check(AudioCapabilityProbe.format(new int[]{8000}, new int[]{1}, new int[]{4}).equals("conversion"),
            "PCM encoding mismatch ignored");
        check(AudioCapabilityProbe.format(new int[]{}, new int[]{}, new int[]{}).equals("unknown"),
            "dynamic formats must not imply incompatibility");
        check(AudioCapabilityProbe.format(null, null, null).equals("unknown"), "missing formats must remain unknown");
        check(AudioCapabilityProbe.inspect().get("capability_query").equals("unavailable"),
            "unavailable framework query must not imply missing hardware");
    }

    private static void testEndpointCleanupPreservesStartupFailure() {
        var order = new java.util.ArrayList<String>();
        RuntimeException original = new IllegalStateException("startup failure");
        RuntimeException stopFailure = new IllegalStateException("stop failed");
        try (AudioEndpointLease capture = new AudioEndpointLease(
                    () -> order.add("capture_stop"), () -> order.add("capture_release"));
             AudioEndpointLease playback = new AudioEndpointLease(
                    () -> { order.add("playback_stop"); throw stopFailure; },
                    () -> { order.add("playback_release"); throw new IllegalStateException("release failed"); })) {
            throw original;
        } catch (RuntimeException error) {
            check(error == original, "cleanup masked the original startup exception");
            check(error.getSuppressed().length == 1 && error.getSuppressed()[0] == stopFailure,
                    "cleanup failure was not preserved as suppressed evidence");
            check(stopFailure.getSuppressed().length == 1, "release error replaced stop error");
        }
        check(order.equals(java.util.List.of("playback_stop", "playback_release", "capture_stop", "capture_release")),
                "failed playback stop/release skipped capture cleanup");
        int[] released = {0};
        AudioEndpointLease lease = new AudioEndpointLease(() -> {}, () -> released[0]++);
        lease.close(); lease.close();
        check(released[0] == 1, "cleanup released the same native endpoint twice");
    }

    private static void testStartupFailureExportsOnlyStableEvidence() {
        var denied = new AudioStartupFailure("create_capture", new SecurityException("token=private-value"));
        check(denied.diagnosticFields().get("error_code").equals("permission_denied"),
                "permission rejection lost its typed startup reason");
        check(denied.diagnosticFields().get("error_class").equals("SecurityException"),
                "export reports wrapper class instead of actual OS error type");
        check(!denied.diagnosticFields().toString().contains("private-value"), "arbitrary error text leaked into diagnostics");
        var route = new AudioStartupFailure("select_uplink_route", new IllegalStateException("no sink"));
        check(route.diagnosticFields().get("error_code").equals("telephony_tx_unavailable"),
                "missing cellular transmit route was mislabeled as Bluetooth network failure");
    }

    private static void testArguments() {
        BridgeArguments loopback = BridgeArguments.parse(new String[] {
            "--listen-host", "127.0.0.1", "--listen-port", "7580"
        });
        check(loopback.listenHost().equals("127.0.0.1"), "loopback host");
        check(loopback.listenPort() == 7580, "listen port");

        BridgeArguments avfPrivate = BridgeArguments.parse(new String[] {
            "--listen-host", "192.168.240.1"
        });
        check(avfPrivate.listenHost().equals("192.168.240.1"), "private host");
        check(avfPrivate.listenPort() == 7580, "default port");

        BridgeArguments dynamicAVF = BridgeArguments.parse(new String[] {
            "--listen-interface", "avf_tap_fixed", "--listen-port", "7580"
        });
        check(dynamicAVF.listenInterface().equals("avf_tap_fixed"), "dynamic AVF interface");
        check(dynamicAVF.listenHost() == null, "dynamic AVF host is resolved at bind time");
    }

    private static void testArgumentFailures() {
        expectFailure(new String[] {}, "missing host");
        expectFailure(new String[] {"--listen-host", "0.0.0.0"}, "wildcard host");
        expectFailure(new String[] {"--listen-host", "8.8.8.8"}, "public host");
        expectFailure(new String[] {"--listen-host", "::1"}, "unsupported IPv6 host");
        expectFailure(new String[] {"--listen-host", "127.0.0.1", "--listen-port", "1023"},
            "privileged port");
        expectFailure(new String[] {"--listen-host", "127.0.0.1", "--listen-port", "65536"},
            "port too large");
        expectFailure(new String[] {"--listen-host", "127.0.0.1", "--unknown", "x"},
            "unknown option");
        expectFailure(new String[] {"--listen-interface", "wlan0"},
            "externally reachable interface");
        expectFailure(new String[] {"--listen-host", "127.0.0.1", "--listen-interface", "avf_tap_fixed"},
            "host and interface are mutually exclusive");
    }

    private static void testHandshake() throws Exception {
        ByteArrayOutputStream response = new ByteArrayOutputStream();
        BridgeProtocol.acceptHandshake(
            new ByteArrayInputStream(BridgeProtocol.CLIENT_HELLO), response);
        check(response.toString(StandardCharsets.US_ASCII).equals("AIRSIMREADY"),
            "ready response");
        check(BridgeProtocol.FRAME_BYTES == 320, "frame bytes");

        boolean failed = false;
        try {
            BridgeProtocol.acceptHandshake(
                new ByteArrayInputStream("AIRSIMPCM2\n".getBytes(StandardCharsets.US_ASCII)),
                new ByteArrayOutputStream());
        } catch (IllegalArgumentException expected) {
            failed = true;
        }
        check(failed, "malformed hello rejected");

        boolean probe = false;
        boolean[] started = {false};
        try {
            BridgeProtocol.acceptHandshake(new ByteArrayInputStream(new byte[0]),
                new ByteArrayOutputStream(), () -> started[0] = true);
        } catch (BridgeProtocol.ProbeClosed expected) {
            probe = true;
        }
        check(probe && !started[0], "liveness probe started audio");
    }

    private static void testStats() {
        BridgeStats stats = new BridgeStats();
        check(stats.snapshot().downlinkSignal().equals("not_observed"), "no frames reported as usable audio");
        stats.recordDownlink(new byte[320], 320);
        check(stats.snapshot().downlinkSignal().equals("all_zero"), "silent PCM reported as observed speech");
        stats.resetAudio();
        byte[] twoFrames = new byte[BridgeProtocol.FRAME_BYTES * 2];
        twoFrames[0] = 0;
        twoFrames[1] = (byte) 0x80;
        stats.recordDownlink(twoFrames, twoFrames.length);
        stats.recordUplink(new byte[BridgeProtocol.FRAME_BYTES], BridgeProtocol.FRAME_BYTES);
        stats.recordRejectedClient();

        BridgeStats.Snapshot snapshot = stats.snapshot();
        check(snapshot.downlinkBytes() == 640, "downlink bytes");
        check(snapshot.downlinkFrames() == 2, "downlink frames");
        check(snapshot.downlinkPeak() == 32768, "downlink peak");
        check(snapshot.downlinkSignal().equals("observed"), "non-zero PCM not distinguished from silence");
        check(snapshot.uplinkBytes() == 320, "uplink bytes");
        check(snapshot.uplinkFrames() == 1, "uplink frames");
        check(snapshot.uplinkPeak() == 0, "silent uplink peak");
        check(snapshot.rejectedClients() == 1, "rejected clients");
        for (Field field : BridgeStats.class.getDeclaredFields()) {
            check(!field.getType().isArray(), "stats retain no frame payloads");
        }
    }

    private static void testReadyRequiresSuccessfulAudioStartup() throws Exception {
        ByteArrayOutputStream failed = new ByteArrayOutputStream();
        boolean threw = false;
        try {
            BridgeProtocol.acceptHandshake(new ByteArrayInputStream(BridgeProtocol.CLIENT_HELLO), failed,
                () -> { throw new java.io.IOException("capture initialization failed"); });
        } catch (java.io.IOException expected) { threw = true; }
        check(threw && failed.size() == 0, "failed audio startup advertised PCM READY");
        ByteArrayOutputStream ready = new ByteArrayOutputStream();
        boolean[] initialized = {false};
        BridgeProtocol.acceptHandshake(new ByteArrayInputStream(BridgeProtocol.CLIENT_HELLO), ready,
            () -> { check(ready.size() == 0, "READY preceded audio initialization"); initialized[0] = true; });
        check(initialized[0] && ready.toString(StandardCharsets.US_ASCII).equals("AIRSIMREADY"),
            "successful audio startup did not preserve protocol");
    }

    private static void testSessionGate() {
        BridgeSessionGate gate = new BridgeSessionGate();
        Object first = new Object();
        Object second = new Object();
        check(gate.tryAcquire(first), "first client accepted");
        check(!gate.tryAcquire(second), "second client rejected");
        gate.release(second);
        check(!gate.tryAcquire(second), "non-owner cannot release session");
        gate.release(first);
        check(gate.tryAcquire(second), "next client accepted after release");
    }

    private static void testNewSessionCannotReuseOldAudioEvidence() {
        BridgeStats stats = new BridgeStats();
        byte[] speech = new byte[320]; speech[1] = 16;
        stats.recordDownlink(speech, speech.length);
        stats.recordUplink(speech, speech.length);
        stats.recordRejectedClient();
        stats.resetAudio();
        check(stats.snapshot().downlinkPeak() == 0 && stats.snapshot().uplinkBytes() == 0,
            "new silent call inherited previous call's successful PCM evidence");
        check(stats.snapshot().rejectedClients() == 1, "new audio session lost listener diagnostics");
    }

    private static void testSamsungAudioContract() {
        check(PhoneAudioBridge.captureSource() == 3, "VOICE_DOWNLINK capture source");
        check(PhoneAudioBridge.playbackUsage() == 2,
            "VOICE_TX uses voice communication usage");
        String[] tags = PhoneAudioBridge.playbackTags();
        check(tags.length == 1 && tags[0].equals("VOICE_TX"), "Samsung VOICE_TX tag");
        check(PhoneAudioBridge.playbackRoute(true, true)
                == PhoneAudioBridge.PlaybackRoute.SAMSUNG_TAG,
            "Samsung tag remains preferred when available");
        check(PhoneAudioBridge.playbackRoute(false, true)
                == PhoneAudioBridge.PlaybackRoute.TELEPHONY_DEVICE,
            "non-Samsung devices select the Android Telephony Tx output");
        check(PhoneAudioBridge.playbackRoute(false, false)
                == PhoneAudioBridge.PlaybackRoute.UNSUPPORTED,
            "missing Samsung tag and Telephony Tx is rejected");
    }

    private static void testCaptureAttributionPackages() throws Exception {
        // A shell UID must use an installed, UID-owned package; ordinary app UIDs must not.
        java.lang.reflect.Method packageForUID;
        try {
            packageForUID = Class.forName("com.airsim.bridge.ShellAttributionContext")
                    .getDeclaredMethod("packageNameForUid", int.class);
        } catch (ReflectiveOperationException missing) {
            throw new AssertionError("PCM capture is missing the root/shell attribution policy", missing);
        }
        check("root".equals(packageForUID.invoke(null, 0)), "root owns the root package");
        check("com.android.shell".equals(packageForUID.invoke(null, 2000)), "Shizuku shell attribution");
        check("com.android.shell".equals(packageForUID.invoke(null, 102000)), "secondary-user shell attribution");
        check("com.android.shell".equals(packageForUID.invoke(null, 1002000)), "profile shell attribution");
        for (int uid : new int[] {-1, -98000, Integer.MIN_VALUE, 1, 1000, 2001, 10000, 100000, 102001, Integer.MAX_VALUE}) {
            check(packageForUID.invoke(null, uid) == null, "non-shell UID must not claim privileged package: " + uid);
        }
    }

    private static void testListenerRecoveryPolicy() {
        check(PhoneAudioBridge.listenerRetryDelayMillis(1) == 250,
            "first listener recovery retry is prompt");
        check(PhoneAudioBridge.listenerRetryDelayMillis(2) == 500,
            "listener recovery backs off");
        check(PhoneAudioBridge.listenerRetryDelayMillis(20) == 5000,
            "listener recovery delay is capped");
    }

    private static void testVoiceTxRouteTimeoutPolicy() {
        check(!PhoneAudioBridge.voiceTxRouteTimedOut(true, 1000, 10000),
            "verified Telephony route survives an uplink gap");
        check(!PhoneAudioBridge.voiceTxRouteTimedOut(false, 0, 10000),
            "route timer waits for first playback");
        check(!PhoneAudioBridge.voiceTxRouteTimedOut(false, 1000, 2999),
            "unverified route remains inside grace period");
        check(PhoneAudioBridge.voiceTxRouteTimedOut(false, 1000, 3000),
            "unverified route fails after grace period");
    }

    private static void expectFailure(String[] args, String name) {
        boolean failed = false;
        try {
            BridgeArguments.parse(args);
        } catch (IllegalArgumentException expected) {
            failed = true;
        }
        check(failed, name);
    }

    private static void check(boolean condition, String name) {
        checks++;
        if (!condition) {
            throw new AssertionError(name);
        }
    }
}
