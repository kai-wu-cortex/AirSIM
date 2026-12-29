package com.airsim.phonecontrol;

import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicInteger;

/** Mac smoke peer. Only the physical endpoints are synthetic; no device, network or audio permissions. */
public final class WeChatLoopbackPeer {
    private static final String OWNER = "10123/42";
    private static final byte[] SECRET = new byte[32];

    static long now() { return System.nanoTime() / 1_000_000L; }
    static void check(boolean ok, String message) { if (!ok) throw new AssertionError(message); }

    static byte[] signal(int period) {
        byte[] samples = new byte[320];
        for (int i = 0; i < 160; i++) samples[2*i+1] = (byte) (i % period < period/2 ? 4 : -4);
        return samples;
    }

    private static final class Pipe implements WeChatPump.Pipe, WeChatStream.Audio,
            WeChatPump.Hardware, WeChatPump.Clock {
        final BlockingQueue<byte[]> up = new ArrayBlockingQueue<>(20);
        final BlockingQueue<byte[]> down = new ArrayBlockingQueue<>(20);
        final AtomicInteger verified = new AtomicInteger();
        volatile boolean stopped, muted, released;
        volatile Throwable error;
        long nextTick;
        Thread pump;
        Pipe(String owner) {
            check(OWNER.equals(owner), "session mismatch");
            pump = new Thread(() -> {
                try { WeChatPump.run(OWNER, this, this, this, () -> !stopped); }
                catch (Throwable e) { error = e; }
                finally { released = true; }
            });
            pump.setDaemon(true);
            pump.start();
        }
        public long now() { return WeChatLoopbackPeer.now(); }
        public void waitForAudio() throws InterruptedException { Thread.sleep(2); }
        public WeChatCall current() { return new WeChatCall(OWNER, muted); }
        public void start() { muted = true; nextTick = now() + 20; }
        public boolean redirected() { return muted; }
        public int extract(byte[] bytes, int offset) {
            check(muted, "Android physical route still active");
            if (now() < nextTick) return 0;
            nextTick += 20;
            // An all-zero frame acknowledges that the complete uplink reached the fake device.
            System.arraycopy(verified.get() == 640 ? new byte[320] : signal(16), 0, bytes, 0, bytes.length);
            return bytes.length;
        }
        public int inject(byte[] bytes, int offset) {
            check(muted, "injection after release");
            if (!Arrays.equals(bytes, new byte[320])) {
                check(Arrays.equals(bytes, signal(8)), "uplink changed");
                verified.incrementAndGet();
            }
            return bytes.length;
        }
        public int read(byte[] bytes, int offset) {
            byte[] next = up.poll();
            if (next == null) return 0;
            System.arraycopy(next, 0, bytes, 0, bytes.length);
            return bytes.length;
        }
        public int write(byte[] bytes, int offset) {
            return down.offer(bytes.clone()) ? bytes.length : 0;
        }
        public void awaitReady() throws Exception {
            check(Arrays.equals(down.poll(2, TimeUnit.SECONDS), new byte[]{1}), "no ready");
        }
        public void writeUp(byte[] data) { up.add(data); }
        public void readDown(byte[] frame) throws Exception {
            byte[] next = down.poll(2, TimeUnit.SECONDS);
            if (next == null) throw new EOFException();
            System.arraycopy(next, 0, frame, 0, frame.length);
        }
        public void close() {
            if (Thread.currentThread() == pump) muted = false;
            stopped = true;
        }
    }

    // Resolve metadata only. No AudioRecord, microphone, installed app or real call is accessed.
    private static void checkPlatformMethods() throws Exception {
        Class<?> audio = Class.forName("android.media.AudioManager");
        Class<?> format = Class.forName("android.media.AudioFormat");
        audio.getMethod("getCallDownlinkExtractionAudioRecord", format);
        audio.getMethod("getCallUplinkInjectionAudioTrack", format);
        Class<?> player = Class.forName("android.media.AudioPlaybackConfiguration");
        player.getMethod("isActive");
        player.getMethod("getClientUid");
        audio.getMethod("getAudioDevicesForAttributes", Class.forName("android.media.AudioAttributes"));
        if (Class.forName("android.os.Build$VERSION").getField("SDK_INT").getInt(null) >= 36) {
            Class.forName("android.media.AudioRouting").getMethod("getRoutedDevices");
            try {
                player.getMethod("getAudioDeviceInfos");
                System.err.println("Android: player multi-device API available");
            } catch (NoSuchMethodException optional) {
                System.err.println("Android: using policy fallback for player routes");
            }
        } else {
            player.getMethod("getAudioDeviceInfo");
        }
        Class<?> capture = Class.forName("android.media.AudioRecordingConfiguration");
        capture.getMethod("getClientUid");
        capture.getMethod("getClientPackageName");
        System.err.println("Android: required framework methods resolved (no audio opened)");
    }

    public static void main(String[] args) throws Exception {
        boolean wifi = args.length == 1 && "wlan".equals(args[0]);
        InetAddress host = InetAddress.getByName("127.0.0.1");
        if (wifi) {
            checkPlatformMethods();
            host = Collections.list(NetworkInterface.getByName("wlan0").getInetAddresses()).stream()
                    .filter(ip -> ip instanceof Inet4Address && ip.isSiteLocalAddress()).findFirst().orElseThrow();
        }
        var state = new WeChatHandoff();
        new SecureRandom().nextBytes(SECRET);
        try (ServerSocket server = new ServerSocket(0, 1, host)) {
            server.setSoTimeout(9000);
            // The launcher passes this disposable test credential privately to the Swift process.
            System.out.println(host.getHostAddress() + " " + server.getLocalPort() + " " +
                    state.arm(OWNER, now()) + " " + Base64.getEncoder().encodeToString(SECRET));
            System.out.flush();
            try (Socket peer = server.accept()) {
                check(!wifi || WeChatWiFi.permits(peer), "non-local test peer");
                peer.setSoTimeout(3000);
                var input = new BufferedReader(new InputStreamReader(peer.getInputStream(), StandardCharsets.US_ASCII));
                check("POST /api/wechat/audio HTTP/1.1".equals(input.readLine()), "wrong path");
                Map<String,String> headers = new TreeMap<>(String.CASE_INSENSITIVE_ORDER);
                for (String line; !(line=input.readLine()).isEmpty();) {
                    String[] pair = line.split(": ", 2);
                    headers.put(pair[0], pair[1]);
                }
                check("airsim-wechat-v1".equals(headers.get("upgrade")), "upgrade missing");
                char[] code = new char[Integer.parseInt(headers.get("content-length"))];
                for (int pos=0; pos<code.length;) {
                    int len = input.read(code, pos, code.length-pos);
                    if (len <= 0) throw new EOFException();
                    pos += len;
                }
                byte[] proof = new String(code).getBytes(StandardCharsets.US_ASCII);
                String nonce = headers.get("x-airsim-vowlan-nonce");
                long timestamp = Long.parseLong(headers.get("x-airsim-vowlan-timestamp"));
                String canonical = VoWLANAuth.canonicalRequest("POST", WeChatWire.PATH, proof, timestamp, nonce);
                check(VoWLANAuth.verify(SECRET, headers.get("x-airsim-vowlan-signature"), canonical,
                        timestamp, System.currentTimeMillis()/1000), "pairing signature");
                Pipe[] audio = new Pipe[1];
                check(WeChatStream.serve(state, peer, SECRET, nonce, proof, WeChatLoopbackPeer::now,
                        () -> true, owner -> audio[0] = new Pipe(owner)), "pairing grant");
                Pipe pipe = audio[0];
                check(pipe != null, "session didn't open");
                pipe.pump.join(1500);
                if (pipe.error != null) throw new AssertionError(pipe.error);
                check(pipe.released && !pipe.muted && pipe.stopped && !state.enabled(now()), "resources not released");
                check(pipe.verified.get() == 640, "too few verified uplink frames " + pipe.verified.get());
                System.err.println("Java ↔ Swift: " + pipe.verified + " verified uplink frames, released and disarmed");
            }
        }
    }
}
