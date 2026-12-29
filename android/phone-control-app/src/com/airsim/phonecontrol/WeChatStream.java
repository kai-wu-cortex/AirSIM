package com.airsim.phonecontrol;

import java.io.Closeable;
import java.io.DataInputStream;
import java.io.IOException;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.UUID;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BooleanSupplier;
import java.util.function.LongSupplier;

/** Runs only after VoWLAN pairing authentication, replay and local-interface checks. */
final class WeChatStream {
    static final byte[] UPGRADE = ("HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\n"
            + "Upgrade: airsim-wechat-v1\r\n\r\n").getBytes(StandardCharsets.US_ASCII);

    interface Audio extends Closeable {
        void awaitReady() throws Exception;
        void readDown(byte[] frame) throws Exception;
        void writeUp(byte[] frame) throws Exception;
    }
    interface Factory { Audio open(String owner) throws Exception; }

    private static void close(Closeable resource) {
        if (resource != null) try { resource.close(); } catch (IOException ignored) {}
    }

    static boolean serve(WeChatHandoff state, Socket peer, byte[] secret, String nonce, byte[] proof,
                         LongSupplier now, BooleanSupplier valid, Factory factory) {
        if (!valid.getAsBoolean() || !nonce.matches("[A-Za-z0-9_-]{22,64}") || proof.length != 43) return false;
        AtomicReference<Audio> current = new AtomicReference<>();
        Runnable disconnect = () -> {
            close(current.getAndSet(null));
            close(peer);
        };
        var session = state.claim(secret, nonce, proof, now.getAsLong(), disconnect);
        if (session == null) return false;
        var watchdog = Executors.newSingleThreadScheduledExecutor();
        String result = "连接已中断，请重新允许本次通话";
        try {
            long begun = now.getAsLong();
            watchdog.scheduleWithFixedDelay(() -> {
                try {
                    if (valid.getAsBoolean() && (session.ready || now.getAsLong() - begun < 5000)) return;
                } catch (RuntimeException ignored) {}
                state.finish(session, "设备连接、通话或权限已改变，接力已停止");
            }, 100, 100, TimeUnit.MILLISECONDS);
            peer.setTcpNoDelay(true);
            peer.setSoTimeout(3000);
            var input = new DataInputStream(peer.getInputStream());
            var output = peer.getOutputStream();
            String challenge = UUID.randomUUID().toString().replace("-", "");
            var wire = new WeChatWire(secret, nonce, challenge, true);
            output.write(UPGRADE);
            output.write(challenge.getBytes(StandardCharsets.US_ASCII));
            byte[] hello = new byte[WeChatWire.SEALED];
            input.readFully(hello);
            byte[] silence = new byte[WeChatWire.PCM];
            if (!Arrays.equals(wire.open(hello), silence) || !session.open || !valid.getAsBoolean()) return true;
            result = "未能确认微信双向音频和安卓静音，已停止接力";
            Audio audio = factory.open(session.owner);
            current.set(audio);
            if (!session.open || !valid.getAsBoolean()) return true;
            audio.awaitReady();
            if (!session.open || !valid.getAsBoolean()) return true;
            output.write(wire.seal(silence)); // authenticated ready, before either side sends voice
            session.ready = true;
            result = "接力已结束，音频已交还微信";
            var uplink = new Thread(() -> {
                try {
                    byte[] encrypted = new byte[WeChatWire.SEALED];
                    while (session.open) {
                        input.readFully(encrypted);
                        byte[] frame = wire.open(encrypted);
                        if (!session.open || !valid.getAsBoolean()) break;
                        audio.writeUp(frame);
                        session.up++;
                        if (hasSignal(frame)) session.upVoice++;
                    }
                } catch (Exception ignored) {
                    // Timeout, EOF and invalid frames all revoke the same one-shot session.
                } finally {
                    disconnect.run();
                }
            }, "AirSIM-WeChat-uplink");
            uplink.start();
            byte[] down = new byte[WeChatWire.PCM];
            while (session.open && !peer.isClosed()) {
                audio.readDown(down);
                if (!session.open || !valid.getAsBoolean()) break;
                output.write(wire.seal(down));
                session.down++;
                if (hasSignal(down)) session.downVoice++;
            }
        } catch (Exception ignored) {
            // Do not log local endpoint, call ownership, proof or PCM.
        } finally {
            watchdog.shutdownNow();
            state.finish(session, result);
            disconnect.run(); // also catches a descriptor opened concurrently with local cancellation
        }
        return true;
    }

    static boolean hasSignal(byte[] pcm) {
        for (int i = 1; i < pcm.length; i += 2)
            if (Math.abs((pcm[i] << 8) | (pcm[i - 1] & 255)) >= 128) return true;
        return false;
    }
}
