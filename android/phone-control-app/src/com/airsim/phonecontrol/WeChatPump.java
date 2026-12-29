package com.airsim.phonecontrol;

import java.io.IOException;
import java.util.function.BooleanSupplier;

/** A single non-blocking pump owns both framework endpoints, including partial startup. */
final class WeChatPump {
    interface Hardware extends AutoCloseable {
        WeChatCall current() throws Exception;
        void start() throws Exception;
        boolean redirected() throws Exception;
        int extract(byte[] frame, int offset);
        int inject(byte[] frame, int offset);
        @Override void close();
    }
    interface Pipe {
        int read(byte[] buffer, int offset) throws Exception;
        int write(byte[] buffer, int offset) throws Exception;
    }
    interface Clock {
        long now();
        void waitForAudio() throws InterruptedException;
    }

    static void run(String owner, Hardware hardware, Pipe pipe, Clock clock, BooleanSupplier live) throws Exception {
        try (hardware) {
            if (!live.getAsBoolean()) return;
            requireOwner(owner, hardware.current());
            hardware.start();
            byte[] silence = new byte[WeChatWire.PCM];
            byte[] down = new byte[WeChatWire.PCM], up = new byte[WeChatWire.PCM];
            long start = clock.now(), nextProbe = start, nextPrime = start;
            boolean ready = false;
            int collected = 0, sent = 0, filled = 0, played = 0;
            long lastUp = start, lastDown = start;
            boolean received = false;
            while (live.getAsBoolean()) {
                long now = clock.now();
                if (!ready) {
                    if (now - start >= 1500) throw new IOException("route unconfirmed");
                    // Only zeroes can be injected while the policy settles. Never expose
                    // pre-route audio to the network or play peer audio on a physical route.
                    if (now >= nextPrime) {
                        if (hardware.inject(silence, 0) < 0) throw new IOException("prime");
                        nextPrime = now + 20;
                    }
                    if (now >= nextProbe) {
                        nextProbe = now + 25;
                        WeChatCall current = hardware.current();
                        requireOwner(owner, current);
                        if (current.isolated() && hardware.redirected()) {
                            if (pipe.write(new byte[] {1}, 0) == 1) {
                                ready = true;
                                lastUp = lastDown = now;
                            }
                        }
                    }
                    if (!ready && pipe.read(up, 0) != 0) throw new IOException("premature audio");
                    clock.waitForAudio();
                    continue;
                }
                if (!hardware.redirected()) throw new IOException("route lost");
                if (now >= nextProbe) {
                    WeChatCall current = hardware.current();
                    requireOwner(owner, current);
                    if (!current.isolated()) throw new IOException("local route");
                    nextProbe = now + 20;
                }
                if (now - lastUp > (received ? 1500 : 3500) || now - lastDown > 1500)
                    throw new IOException("audio stalled");
                if (filled < up.length) filled += checked(pipe.read(up, filled));
                if (filled == up.length) {
                    played += checked(hardware.inject(up, played));
                    if (played == up.length) {
                        lastUp = now;
                        received = true;
                        filled = played = 0;
                    }
                } else if (!received && now >= nextPrime) {
                    checked(hardware.inject(silence, 0));
                    nextPrime = now + 20;
                }
                if (collected < down.length) collected += checked(hardware.extract(down, collected));
                if (collected == down.length) {
                    sent += checked(pipe.write(down, sent));
                    if (sent == down.length) {
                        lastDown = now;
                        collected = sent = 0;
                    }
                }
                clock.waitForAudio();
            }
        }
    }

    private static void requireOwner(String owner, WeChatCall call) throws IOException {
        if (call == null || !owner.equals(call.identity())) throw new IOException("call changed");
    }

    private static int checked(int count) throws IOException {
        if (count < 0) throw new IOException("audio I/O");
        return count;
    }
}
