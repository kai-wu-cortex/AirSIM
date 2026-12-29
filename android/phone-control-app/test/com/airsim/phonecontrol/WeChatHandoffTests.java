package com.airsim.phonecontrol;

import java.security.GeneralSecurityException;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.atomic.AtomicInteger;

public final class WeChatHandoffTests {
    static int checks;
    static void check(boolean ok, String label) {
        if (!ok) throw new AssertionError(label);
        checks++;
    }

    static final byte[] key = new byte[32];
    static final String request = "1234567890abcdef1234567890abcdef";
    static final String challenge = "fedcba0987654321fedcba0987654321";

    static void ownership() {
        var mic = new WeChatCall.Capture(10123, 19, true, false, false);
        var speaker = new WeChatCall.Player(10123, false);
        var call = WeChatCall.identify(true, List.of(mic), List.of(speaker));
        check(call != null && call.identity().equals("10123/19"), "single active WeChat call");
        check(!call.isolated(), "speaker is not isolated");
        check(WeChatCall.identify(false, List.of(mic), List.of(speaker)) == null, "carrier mode");
        check(WeChatCall.identify(true, List.of(mic), List.of()) == null, "voice message is not a call");
        check(WeChatCall.identify(true, List.of(mic, mic), List.of(speaker)) == null, "mixed capture");
        check(WeChatCall.identify(true, List.of(mic), List.of(speaker, new WeChatCall.Player(10124, true))) == null, "mixed output");
        for (var invalid : List.of(new WeChatCall.Capture(10123, 19, false, false, false),
                new WeChatCall.Capture(10123, 19, true, true, false),
                new WeChatCall.Capture(-1, 19, true, false, false),
                new WeChatCall.Capture(10123, 0, true, false, false))) {
            check(WeChatCall.identify(true, List.of(invalid), List.of(speaker)) == null, "ambiguous input");
        }
        var routed = new WeChatCall.Capture(10123, 19, true, false, true);
        var remote = new WeChatCall.Player(10123, true);
        check(!WeChatCall.identify(true, List.of(routed), List.of(speaker, remote)).isolated(), "second speaker");
        check(!WeChatCall.identify(true, List.of(mic), List.of(remote)).isolated(), "local microphone");
        check(WeChatCall.identify(true, List.of(routed), List.of(remote)).isolated(), "both endpoints isolated");
    }

    static void authorization() throws Exception {
        var state = new WeChatHandoff();
        AtomicInteger stops = new AtomicInteger();
        check(state.claim(key, request, new byte[0], 0, stops::incrementAndGet) == null, "default off");
        String code = state.arm("10123/19", 50);
        check(code.matches("[0-9]{6}"), "six digit PIN");
        byte[] proof = WeChatWire.claim(key, request, code);
        check(state.claim(key, request, proof, 60_050, stops::incrementAndGet) == null, "expiry");
        code = state.arm("10123/19", 70_000);
        proof = WeChatWire.claim(key, request, code);
        for (int i = 0; i < 3; i++)
            check(state.claim(key, challenge, proof, 70_000, stops::incrementAndGet) == null, "wrong request");
        check(state.claim(key, request, proof, 70_100, stops::incrementAndGet) == null, "three strikes");
        code = state.arm("10123/19", 90_000);
        proof = WeChatWire.claim(key, request, code);
        var session = state.claim(key, request, proof, 90_001, stops::incrementAndGet);
        check(session != null && session.owner.equals("10123/19") && session.open, "bound to original call");
        check(state.claim(key, request, proof, 90_002, stops::incrementAndGet) == null, "single use");
        state.cancel();
        check(!session.open && stops.get() == 1, "local cancel");
        code = state.arm("10123/22", 100_000);
        var second = state.claim(key, request, WeChatWire.claim(key, request, code), 100_000, stops::incrementAndGet);
        state.finish(session, "stale");
        check(second.open, "stale close must not affect next call");
        state.finish(second, "done");
        check(!second.open && !state.enabled(100_001), "remote disconnect disarms");
    }

    static void framing() throws Exception {
        var tx = new WeChatWire(key, request, challenge, true);
        var rx = new WeChatWire(key, request, challenge, false);
        byte[] frame = new byte[WeChatWire.PCM];
        for (int i = 0; i < frame.length; i++) frame[i] = (byte) i;
        byte[] first = tx.seal(frame);
        check(first.length == 336 && Arrays.equals(rx.open(first), frame), "downlink");
        check(Arrays.equals(tx.open(rx.seal(frame)), frame), "uplink");
        for (var peer : List.of(rx, new WeChatWire(key, request, challenge, true),
                new WeChatWire(key, challenge, request, false))) {
            try {
                peer.open(first);
                throw new AssertionError("replay, reflection or old connection accepted");
            } catch (GeneralSecurityException expected) { checks++; }
        }
        byte[] changed = tx.seal(frame);
        changed[0] ^= 1;
        try {
            rx.open(changed);
            throw new AssertionError("bad tag");
        } catch (GeneralSecurityException expected) { checks++; }
    }

    public static void main(String[] args) throws Exception {
        check(WeChatWiFi.matches("wlan0", "192.168.7.1", "192.168.7.20", 24), "same Wi-Fi");
        check(WeChatWiFi.matches("ap0", "10.0.0.1", "10.0.0.24", 24), "Wi-Fi hotspot");
        check(!WeChatWiFi.matches("wlan0", "192.168.7.1", "192.168.8.20", 24), "other subnet");
        check(!WeChatWiFi.matches("wlan0", "10.0.0.1", "10.0.0.1", 24), "same host");
        check(!WeChatWiFi.matches("wlan0", "100.64.1.1", "100.64.1.2", 24), "overlay");
        check(!WeChatWiFi.matches("wlan0", "192.168.7.1", "192.168.8.20", 0), "unbounded mask");
        for (String name : new String[]{"lo", "tun0", "rmnet0", "tailscale0", "eth0"})
            check(!WeChatWiFi.matches(name, "10.0.0.1", "10.0.0.2", 24), "non-Wi-Fi interface");
        ownership();
        authorization();
        framing();
        WeChatPumpTests.test();
        WeChatRoutingTests.test();
        WeChatStreamTests.test();
        System.out.println("WeChat handoff: " + checks + " checks passed");
    }
}
