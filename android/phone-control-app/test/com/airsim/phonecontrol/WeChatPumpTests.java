package com.airsim.phonecontrol;

import java.io.IOException;
import java.util.Arrays;

final class WeChatPumpTests {
    static final String OWNER = "10123/19";
    static final class Rig implements WeChatPump.Hardware, WeChatPump.Pipe, WeChatPump.Clock {
        long now;
        boolean started, ready, closed, muted = true, sendUplink = true, blockWrites;
        int down, up, primes, stop = 300, changeOwnerAt = 10000, dropRouteAt = 10000;
        String owner = OWNER;
        public long now() { return now; }
        public void waitForAudio() { now += 5; }
        public WeChatCall current() { return new WeChatCall(now >= changeOwnerAt ? "10123/20" : owner, started && muted && now >= 25); }
        public void start() { started = true; }
        public boolean redirected() { return now >= 25 && now < dropRouteAt; }
        public int extract(byte[] data, int offset) {
            if (!ready || !muted || now >= dropRouteAt) throw new AssertionError("unsafe extract");
            Arrays.fill(data, offset, offset + 80, (byte) 7);
            return 80;
        }
        public int inject(byte[] data, int offset) {
            if (data[offset] == 0) primes++;
            else {
                if (!ready || !muted || now >= dropRouteAt || data[offset] != 9) throw new AssertionError("unsafe injection");
                up++;
            }
            return 80;
        }
        public int read(byte[] data, int offset) throws IOException {
            if (now >= stop) throw new IOException("EOF");
            if (!ready || !sendUplink) return 0;
            Arrays.fill(data, offset, offset + 80, (byte) 9);
            return 80;
        }
        public int write(byte[] data, int offset) {
            if (blockWrites) return 0;
            if (data.length == 1 && data[0] == 1) { ready = true; return 1; }
            if (!ready || !muted || now >= dropRouteAt || data[offset] != 7) throw new AssertionError("unsafe delivery");
            down++;
            return Math.min(160, data.length - offset);
        }
        public void close() { closed = true; }
        void run() throws Exception {
            try { WeChatPump.run(OWNER, this, this, this, () -> now < 6000); }
            catch (IOException expected) { /* all sessions terminate */ }
            if (!closed || now >= 6000) throw new AssertionError("hardware not released or no timeout");
        }
    }

    static void test() throws Exception {
        var ok = new Rig(); ok.run();
        WeChatHandoffTests.check(ok.ready && ok.primes > 0 && ok.down > 0 && ok.up > 0, "partial PCM I/O both ways");
        var wrong = new Rig(); wrong.owner = "10000/4"; wrong.run();
        WeChatHandoffTests.check(!wrong.started && !wrong.ready, "call changed before accept");
        var audible = new Rig(); audible.muted = false; audible.stop = 5000; audible.run();
        WeChatHandoffTests.check(!audible.ready && audible.down == 0 && audible.up == 0 && audible.now < 3000, "never fall back to speaker");
        var change = new Rig(); change.changeOwnerAt = 145; change.run();
        WeChatHandoffTests.check(change.ready && change.now < 260, "stop after ownership change");
        var route = new Rig(); route.dropRouteAt = 105; route.run();
        WeChatHandoffTests.check(route.ready && route.now == 105, "stop on route loss");
        var stall = new Rig(); stall.sendUplink = false; stall.stop = 5000; stall.run();
        WeChatHandoffTests.check(stall.ready && stall.now < 5000, "silent peer timeout");
        var blocked = new Rig(); blocked.blockWrites = true; blocked.stop = 5000; blocked.run();
        WeChatHandoffTests.check(!blocked.ready && blocked.now < 5000, "backpressure timeout");
    }
}
