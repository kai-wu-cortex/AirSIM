package com.airsim.phonecontrol;

import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import static com.airsim.phonecontrol.WeChatHandoffTests.*;

final class WeChatStreamTests {
    static long now() { return TimeUnit.NANOSECONDS.toMillis(System.nanoTime()); }

    static class Audio implements WeChatStream.Audio {
        volatile boolean closed;
        final AtomicInteger sent = new AtomicInteger(), injected = new AtomicInteger();
        public void awaitReady() {}
        public void readDown(byte[] data) throws Exception {
            Thread.sleep(10);
            if (closed) throw new EOFException();
            Arrays.fill(data, (byte) 42);
            sent.incrementAndGet();
        }
        public void writeUp(byte[] data) {
            if (data.length != WeChatWire.PCM || data[0] != 24) throw new AssertionError("unexpected uplink");
            injected.incrementAndGet();
        }
        public void close() { closed = true; }
    }

    static void test() throws Exception {
        for (String scenario : new String[]{"off", "invalid", "unpaired", "drop", "cancel", "revoke", "duplex", "badTag"}) {
            var state = new WeChatHandoff();
            String pin = scenario.equals("off") ? "000000" : state.arm("10123/85", now());
            byte[] proof = WeChatWire.claim(key, request, pin);
            if (scenario.equals("invalid")) proof[0] ^= 1;
            var audio = new Audio();
            var opened = new AtomicBoolean();
            var live = new AtomicBoolean(!scenario.equals("unpaired"));
            try (var listener = new ServerSocket(0, 1, InetAddress.getLoopbackAddress());
                 var client = new Socket(listener.getInetAddress(), listener.getLocalPort());
                 var server = listener.accept()) {
                client.setSoTimeout(4000);
                var worker = new FutureTask<>(() -> WeChatStream.serve(state, server, key, request, proof,
                        WeChatStreamTests::now, live::get, owner -> {
                            if (!owner.equals("10123/85")) throw new AssertionError();
                            opened.set(true);
                            return audio;
                        }));
                new Thread(worker).start();
                if (scenario.equals("off") || scenario.equals("invalid") || scenario.equals("unpaired")) {
                    check(!worker.get(1, TimeUnit.SECONDS) && !opened.get(), scenario);
                    continue;
                }
                var in = new DataInputStream(client.getInputStream());
                var out = client.getOutputStream();
                byte[] header = new byte[WeChatStream.UPGRADE.length];
                in.readFully(header);
                check(Arrays.equals(header, WeChatStream.UPGRADE), "upgrade");
                byte[] nonce = new byte[32];
                in.readFully(nonce);
                var wire = new WeChatWire(key, request, new String(nonce, StandardCharsets.US_ASCII), false);
                check(!opened.get(), "no route before client proves liveness");
                if (scenario.equals("drop")) {
                    client.close();
                    check(worker.get(1, TimeUnit.SECONDS) && !opened.get(), "aborted challenge");
                    continue;
                }
                byte[] data = new byte[WeChatWire.PCM];
                byte[] sealed = new byte[WeChatWire.SEALED];
                out.write(wire.seal(data));
                in.readFully(sealed);
                check(Arrays.equals(wire.open(sealed), data), "ready confirmation");
                if (scenario.equals("cancel")) state.cancel();
                if (scenario.equals("revoke")) live.set(false);
                if (scenario.equals("duplex")) {
                    Arrays.fill(data, (byte) 24);
                    for (int i = 0; i < 8; i++) {
                        out.write(wire.seal(data));
                        in.readFully(sealed);
                        check(wire.open(sealed)[0] == 42, "remote voice");
                    }
                    check(audio.injected.get() >= 5, "iPhone voice");
                    client.shutdownOutput();
                }
                if (scenario.equals("badTag")) out.write(new byte[WeChatWire.SEALED]);
                check(worker.get(2, TimeUnit.SECONDS) && audio.closed && !state.enabled(now()), "closed " + scenario);
                if (!scenario.equals("duplex")) check(audio.injected.get() == 0, "no injection " + scenario);
            }
        }
    }
}
