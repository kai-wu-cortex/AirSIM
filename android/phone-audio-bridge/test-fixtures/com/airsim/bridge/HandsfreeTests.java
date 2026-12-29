package com.airsim.bridge;

import android.media.AudioAttributes;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.AudioTrack;
import java.io.DataInputStream;
import java.io.IOException;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.util.Arrays;
import java.util.concurrent.FutureTask;
import java.util.concurrent.atomic.AtomicBoolean;

/** Synthetic OS endpoints; real signed loopback handshake and duplex streaming. */
public final class HandsfreeTests {
    static int checks;
    static void check(boolean value, String label) {
        if (!value) throw new AssertionError(label);
        checks++;
    }

    private static class Platform implements VirtualHandsfree.Platform {
        String failure = "";
        int opened, modes, redirects;
        public boolean permitted() { return !failure.equals("permission"); }
        public boolean inCarrierCall() { return !failure.equals("mode") && (!failure.equals("ended") || modes++ == 0); }
        public boolean supported() { return !failure.equals("unsupported"); }
        public AudioRecord downlink() {
            opened++;
            if (failure.equals("capture")) return null;
            var rx = PhoneAudioBridge.createAudioRecord(3200);
            rx.setPreferredDevice(new android.media.AudioDeviceInfo(true));
            return rx;
        }
        public AudioTrack uplink() {
            redirects++;
            if (failure.equals("playback")) return null;
            if (failure.equals("denied")) throw new SecurityException("private error");
            return new AudioTrack.Builder().build();
        }
    }

    public static void main(String[] args) throws Exception {
        byte[] secret = new byte[32];
        new java.security.SecureRandom().nextBytes(secret);
        var signer = new HandsfreePermit(secret);
        var verifier = new HandsfreePermit(secret);
        byte[] proof = signer.issue(12345, 4000);
        check(!verifier.consume(12344,4001,proof), "wrong socket");
        check(!verifier.consume(12345,7001,proof), "expired");
        check(!verifier.consume(12345,3999,proof), "future");
        check(!new HandsfreePermit(new byte[32]).consume(12345,4001,proof), "stale child");
        proof[47] ^= 1;
        check(!verifier.consume(12345,4001,proof), "tamper");
        proof[47] ^= 1;
        check(verifier.consume(12345,4001,proof), "valid");
        check(!verifier.consume(12345,4001,proof), "replay");
        try {
            BridgeProtocol.readMediaHello(new java.io.ByteArrayInputStream("AIRSIMHF01\n".getBytes()));
            throw new AssertionError("unsigned request allowed");
        } catch (IllegalArgumentException expected) { checks++; }
        testMixedHandshake(signer, verifier);
        android.os.Build.VERSION.SDK_INT = 32;
        try (var result = VirtualHandsfree.open(BridgeProtocol.Mode.HANDSFREE_MIXED)) {
            check(!result.ready() && result.result().equals("sdk"), "unsupported SDK opened endpoints");
        }
        android.os.Build.VERSION.SDK_INT = 33;
        var checkOnly = new Platform();
        check("available".equals(VirtualHandsfree.probe(checkOnly)) && checkOnly.opened == 0, "probe opened audio");
        checkOnly.failure = "permission";
        check("permission".equals(VirtualHandsfree.probe(checkOnly)) && checkOnly.opened == 0, "permission probe");
        for (String failure : new String[]{"permission","mode","unsupported","capture","playback","denied","ended"}) {
            var platform = new Platform();
            platform.failure = failure;
            try (var result = VirtualHandsfree.open(platform)) {
                check(!result.ready() && result.result().equals(failure.equals("denied") ? "permission" : failure), failure);
                if (java.util.List.of("permission","mode","unsupported").contains(failure))
                    check(platform.opened == 0, "gate before endpoints");
            }
            check(AudioRecord.live == 0 && AudioTrack.live == 0, "partial setup leaked");
        }
        testTrackWrites();
        UplinkPlaybackTests.run();
        exchange(signer,verifier,false,false);
        stalledTrackReleasesSession(signer, verifier);
        exchange(signer,verifier,true,false);
        testMixedRollback();
        exchange(signer,verifier,false,true);
        exchange(signer,verifier,true,true);
        AudioAttributes.samsungTag = true;
        try { exchange(signer,verifier,false,true); }
        finally { AudioAttributes.samsungTag = false; }
        AudioTrack.rejectNativeBuild = true;
        try { exchange(signer,verifier,false,true); }
        finally { AudioTrack.rejectNativeBuild = false; }
        System.out.println("HandsfreeTests passed: "+checks+" checks, synthetic duplex and rollback");
    }

    private static void testMixedHandshake(HandsfreePermit signer, HandsfreePermit verifier) throws Exception {
        byte[] header = "AIRSIMHF03\n".getBytes(java.nio.charset.StandardCharsets.US_ASCII);
        try {
            BridgeProtocol.readMediaHello(new java.io.ByteArrayInputStream(header));
            throw new AssertionError("unsigned mixed session accepted");
        } catch (IllegalArgumentException expected) { checks++; }
        byte[] request = Arrays.copyOf(header, header.length + HandsfreePermit.SIZE);
        try {
            BridgeProtocol.readMode(new java.io.ByteArrayInputStream(request), verifier, 12345, () -> 1000);
            throw new AssertionError("invalid proof accepted");
        } catch (IOException expected) { checks++; }
        System.arraycopy(signer.issue(12345, 1000), 0, request, header.length, HandsfreePermit.SIZE);
        check(BridgeProtocol.readMode(new java.io.ByteArrayInputStream(request), verifier, 12345, () -> 1000)
                == BridgeProtocol.Mode.HANDSFREE_MIXED, "valid permit did not select mixed route");
        try {
            BridgeProtocol.readMode(new java.io.ByteArrayInputStream(request), verifier, 12345, () -> 1000);
            throw new AssertionError("replayed proof accepted");
        } catch (IOException expected) { checks++; }
    }

    private static void testMixedRollback() {
        AudioManager.denyQuery = false;
        for (String failure : new String[]{"missing", "rejected", "wrong_sink", "permission", "mode",
                "unsupported", "capture", "ended"}) {
            AudioManager.exposeTx = !failure.equals("missing");
            AudioTrack.rejectSink = failure.equals("rejected");
            AudioTrack.wrongRoute = failure.equals("wrong_sink");
            var platform = new Platform();
            platform.failure = failure;
            try (var result = VirtualHandsfree.open(platform, BridgeProtocol.Mode.HANDSFREE_MIXED)) {
                String reason = switch (failure) {
                    case "missing", "rejected", "wrong_sink" -> "tx_route";
                    default -> failure;
                };
                check(!result.ready() && result.result().equals(reason), "mixed failure: "+failure);
                check(platform.redirects == 0, "mixed opened system injection");
            } finally {
                AudioTrack.rejectSink = AudioTrack.wrongRoute = false;
            }
            check(AudioRecord.live==0 && AudioTrack.live==0, "mixed setup leaked "+failure);
        }
    }

    private static void testTrackWrites() throws Exception {
        var running = new AtomicBoolean(true);
        byte[] frame = new byte[320];
        for (int i = 0; i < frame.length; i++) frame[i] = (byte) i;
        var played = new java.io.ByteArrayOutputStream();
        AudioTrack partial = new AudioTrack() {
            int attempts;
            @Override public int write(byte[] data, int offset, int count, int mode) {
                check(mode == 1, "blocking AudioTrack.write can strand the owner");
                // Two bursts of 26 zero writes exceed the limit only if progress is ignored.
                if (++attempts % 27 != 0) return 0;
                int progress = Math.min(count, 160);
                played.write(data, offset, progress);
                return progress;
            }
        };
        check(PhoneAudioBridge.writeTrackFrame(partial, frame, frame.length, running)
                && Arrays.equals(played.toByteArray(), frame), "zero and short writes lost or repeated audio");
        AudioTrack failed = new AudioTrack() {
            @Override public int write(byte[] data, int offset, int count, int mode) { return -6; }
        };
        try {
            PhoneAudioBridge.writeTrackFrame(failed, frame, frame.length, running);
            throw new AssertionError("negative write ignored");
        } catch (IOException expected) {
            check(expected.getMessage().contains("-6"), "lost negative write result");
        }
        Thread.currentThread().interrupt();
        try {
            check(!PhoneAudioBridge.writeTrackFrame(failed, frame, frame.length, running),
                    "interrupted writer touched playback");
        } finally {
            Thread.interrupted();
        }
        AudioTrack cancelled = new AudioTrack() {
            @Override public int write(byte[] data, int offset, int count, int mode) {
                if (!running.getAndSet(false)) throw new AssertionError("retried after shutdown");
                return 0;
            }
        };
        check(!PhoneAudioBridge.writeTrackFrame(cancelled, frame, frame.length, running),
                "closed session counted an incomplete frame");
    }

    private static void stalledTrackReleasesSession(HandsfreePermit signer, HandsfreePermit verifier) throws Exception {
        var logs = new java.io.ByteArrayOutputStream();
        var original = System.out;
        try {
            System.setOut(new java.io.PrintStream(logs));
            AudioTrack.stallWrites = true;
            exchange(signer, verifier, true, false);
            exchange(signer, verifier, false, true);
        } finally {
            AudioTrack.stallWrites = false;
            System.setOut(original);
        }
        String output = logs.toString(java.nio.charset.StandardCharsets.UTF_8);
        check(output.contains("\"event\":\"uplink_error\"")
                && output.contains("\"error_code\":\"playback_write_stalled\"")
                && output.contains("\"event\":\"client_closed\""), "missing stall or closure diagnostics");
    }

    static void exchange(HandsfreePermit signer, HandsfreePermit verifier, boolean denied, boolean mixed) throws Exception {
        var platform = new Platform();
        if (denied) platform.failure = "permission";
        FutureTask<VirtualHandsfree.Platform> future = new FutureTask<>(() -> platform);
        future.run();
        var task = VirtualHandsfree.class.getDeclaredField("contextTask");
        task.setAccessible(true);
        task.set(null, future);
        boolean bindTx = (denied || mixed) && !AudioAttributes.samsungTag;
        AudioManager.denyQuery = !bindTx;
        AudioManager.exposeTx = bindTx;
        AudioTrack.bindings = 0;
        AudioTrack.received = null;
        var handle = PhoneAudioBridge.class.getDeclaredMethod("handleClient", Socket.class,
                long.class, BridgeStats.class, HandsfreePermit.class);
        handle.setAccessible(true);
        try (var listener = new ServerSocket(0,1,InetAddress.getLoopbackAddress());
             var client = new Socket(listener.getInetAddress(),listener.getLocalPort());
             var server = listener.accept()) {
            client.setSoTimeout(2000);
            var stats = new BridgeStats();
            FutureTask<Void> pump = new FutureTask<>(() -> {
                handle.invoke(null,server,0L,stats,verifier);
                return null;
            });
            Thread worker = new Thread(pump);
            worker.setDaemon(true);
            worker.start();
            client.getOutputStream().write((mixed ? "AIRSIMHF03\n" : "AIRSIMHF01\n")
                    .getBytes(java.nio.charset.StandardCharsets.US_ASCII));
            client.getOutputStream().write(signer.issue(client.getLocalPort(),1000));
            DataInputStream input = new DataInputStream(client.getInputStream());
            byte[] ready = new byte[BridgeProtocol.SERVER_READY.length];
            input.readFully(ready);
            check(Arrays.equals(ready,BridgeProtocol.SERVER_READY),"no READY");
            check(platform.opened == (denied ? 0 : 1), "wrong backend");
            check(platform.redirects == (denied || mixed ? 0 : 1), "wrong injection backend");
            check(AudioTrack.bindings == (bindTx ? 1 : 0), "wrong Telephony Tx binding");
            byte[] frame = new byte[320];
            input.readFully(frame);
            check(frame[0]==64 && frame[319]==0, "simulated downlink not delivered");
            Arrays.fill(frame,(byte)21);
            client.getOutputStream().write(frame);
            if (!AudioTrack.stallWrites) {
                for (int i=0;i<100 && AudioTrack.received==null;i++) Thread.sleep(5);
                check(AudioTrack.received!=null && AudioTrack.received.length==(bindTx && !AudioTrack.rejectNativeBuild ? 3840 : 320)
                        && AudioTrack.received[0]==21,"simulated uplink not delivered");
                client.shutdownOutput();
            } else if (denied) {
                // On the ordinary PCM path, a failed TX is isolated from the
                // working downlink. The call owner, not the writer, closes it.
                Thread.sleep(500);
                input.readFully(frame);
                check(frame[0] == 64 && !server.isClosed(), "stalled TX shut down working capture");
                client.shutdownOutput();
            }
            pump.get(3,java.util.concurrent.TimeUnit.SECONDS);
            if (AudioTrack.stallWrites)
                check(server.isClosed() && stats.snapshot().uplinkBytes()==0, "stuck session or false uplink");
            check(AudioRecord.live == 0 && AudioTrack.live == 0, "leaked after disconnect");
        }
    }
}
