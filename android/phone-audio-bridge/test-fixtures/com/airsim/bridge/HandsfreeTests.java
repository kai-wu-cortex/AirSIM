package com.airsim.bridge;

import android.media.AudioRecord;
import android.media.AudioTrack;
import java.io.DataInputStream;
import java.io.IOException;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.util.Arrays;
import java.util.concurrent.FutureTask;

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
        exchange(signer,verifier,false,1);
        exchange(signer,verifier,true,1);
        for (int variant = 2; variant <= 3; variant++) {
            byte[] noPermit = ("AIRSIMHF0"+variant+"\n").getBytes(java.nio.charset.StandardCharsets.US_ASCII);
            try {
                BridgeProtocol.readMediaHello(new java.io.ByteArrayInputStream(noPermit));
                throw new AssertionError("unsigned handsfree variant");
            } catch (IllegalArgumentException expected) { checks++; }
            try {
                BridgeProtocol.readMode(new java.io.ByteArrayInputStream(Arrays.copyOf(noPermit,59)),
                        verifier, 12345, () -> 1000);
                throw new AssertionError("invalid handsfree permit");
            } catch (IOException expected) { checks++; }
            var mode = variant == 2 ? BridgeProtocol.Mode.HANDSFREE_BOUND : BridgeProtocol.Mode.HANDSFREE_MIXED;
            android.media.AudioManager.denyQuery = false;
            for (String failure : new String[]{"missing","rejected","wrong_sink","permission","ended"}) {
                android.media.AudioManager.exposeTx = !failure.equals("missing");
                AudioTrack.rejectSink = failure.equals("rejected");
                AudioTrack.wrongRoute = failure.equals("wrong_sink");
                var platform = new Platform();
                platform.failure = failure;
                try (var session = VirtualHandsfree.open(platform,mode)) {
                    check(!session.ready(), "opened after "+failure);
                    String expected = switch (failure) {
                        case "ended", "permission" -> failure;
                        default -> "tx_route";
                    };
                    check(expected.equals(session.result()), "incorrect failure "+session.result());
                } finally {
                    AudioTrack.rejectSink = AudioTrack.wrongRoute = false;
                }
                check(AudioRecord.live==0 && AudioTrack.live==0, "partial setup leaked "+failure);
            }
            exchange(signer,verifier,false,variant);
            exchange(signer,verifier,true,variant);
        }
        System.out.println("HandsfreeTests passed: "+checks+" checks, synthetic duplex and rollback");
    }

    static void exchange(HandsfreePermit signer, HandsfreePermit verifier, boolean denied, int variant) throws Exception {
        var platform = new Platform();
        if (denied) platform.failure = "permission";
        FutureTask<VirtualHandsfree.Platform> future = new FutureTask<>(() -> platform);
        future.run();
        var task = VirtualHandsfree.class.getDeclaredField("contextTask");
        task.setAccessible(true);
        task.set(null, future);
        android.media.AudioManager.denyQuery = !denied && variant==1;
        android.media.AudioManager.exposeTx = denied || variant!=1;
        AudioTrack.bindings = 0;
        AudioTrack.received = null;
        var handle = PhoneAudioBridge.class.getDeclaredMethod("handleClient", Socket.class,
                long.class, BridgeStats.class, HandsfreePermit.class);
        handle.setAccessible(true);
        try (var listener = new ServerSocket(0,1,InetAddress.getLoopbackAddress());
             var client = new Socket(listener.getInetAddress(),listener.getLocalPort());
             var server = listener.accept()) {
            client.setSoTimeout(2000);
            FutureTask<Void> pump = new FutureTask<>(() -> {
                handle.invoke(null,server,0L,new BridgeStats(),verifier);
                return null;
            });
            Thread worker = new Thread(pump);
            worker.setDaemon(true);
            worker.start();
            client.getOutputStream().write(("AIRSIMHF0"+variant+"\n").getBytes(java.nio.charset.StandardCharsets.US_ASCII));
            client.getOutputStream().write(signer.issue(client.getLocalPort(),1000));
            DataInputStream input = new DataInputStream(client.getInputStream());
            byte[] ready = new byte[BridgeProtocol.SERVER_READY.length];
            input.readFully(ready);
            check(Arrays.equals(ready,BridgeProtocol.SERVER_READY),"no READY");
            check(platform.opened == (denied ? 0 : 1), "wrong backend");
            check(platform.redirects == (denied || variant==3 ? 0 : 1), "incorrect injection backend");
            check(AudioTrack.bindings == (denied || variant!=1 ? 1 : 0), "Telephony Tx binding");
            byte[] frame = new byte[320];
            input.readFully(frame);
            check(frame[0]==64 && frame[319]==0, "simulated downlink not delivered");
            Arrays.fill(frame,(byte)21);
            client.getOutputStream().write(frame);
            for (int i=0;i<100 && AudioTrack.received==null;i++) Thread.sleep(5);
            check(AudioTrack.received!=null && AudioTrack.received.length==(denied||variant==3?3840:320)
                    && AudioTrack.received[0]==21,"simulated uplink not delivered");
            client.shutdownOutput();
            pump.get(3,java.util.concurrent.TimeUnit.SECONDS);
            check(AudioRecord.live == 0 && AudioTrack.live == 0, "leaked after disconnect");
        }
    }
}
