package com.airsim.phonecontrol;

import android.os.ParcelFileDescriptor;
import android.os.SystemClock;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;

import java.io.FileDescriptor;
import java.io.IOException;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.BooleanSupplier;

/** Only the Shizuku user service owns the redirect. No listening PCM socket or carrier permit. */
final class WeChatBridge {
    private final AtomicBoolean busy = new AtomicBoolean();

    String probe(WeChatRedirect hardware) throws Exception {
        if (busy.get()) return "error:微信接力正在使用";
        WeChatCall current = hardware.current();
        if (current == null) return "error:未识别到独占的微信语音通话。请先接通，确认微信使用系统通话音频";
        if (current.isolated()) return "error:通话已被其他音频路由接管";
        return current.identity();
    }

    String open(String owner, ParcelFileDescriptor socket, WeChatRedirect hardware, BooleanSupplier live)
            throws Exception {
        boolean acquired = false, launched = false;
        try {
            if (!WeChatHandoff.validOwner(owner) || !live.getAsBoolean()
                    || !(acquired = busy.compareAndSet(false, true))) return "error:通话已改变或接力忙";
            Thread worker = new Thread(() -> {
                try (socket) {
                    FileDescriptor fd = socket.getFileDescriptor();
                    Os.fcntlInt(fd, OsConstants.F_SETFL,
                            Os.fcntlInt(fd, OsConstants.F_GETFL, 0) | OsConstants.O_NONBLOCK);
                    WeChatPump.run(owner, hardware, new Pipe(fd), new WeChatPump.Clock() {
                        public long now() { return SystemClock.elapsedRealtime(); }
                        public void waitForAudio() throws InterruptedException { Thread.sleep(4); }
                    }, live);
                } catch (Exception | LinkageError error) {
                    android.util.Log.i("AirSIMShizuku", "wechat_redirect_end type=" + error.getClass().getSimpleName());
                } finally {
                    busy.set(false);
                }
            }, "AirSIM-WeChat-audio");
            worker.start();
            launched = true;
            return "ok";
        } finally {
            if (!launched) {
                if (acquired) busy.set(false);
                socket.close();
            }
        }
    }

    private record Pipe(FileDescriptor fd) implements WeChatPump.Pipe {
        public int read(byte[] data, int offset) throws Exception {
            try {
                int n = Os.read(fd, data, offset, data.length - offset);
                if (n == 0) throw new IOException("peer closed");
                return n;
            } catch (ErrnoException error) {
                if (error.errno == OsConstants.EAGAIN) return 0;
                throw error;
            }
        }
        public int write(byte[] data, int offset) throws Exception {
            try {
                return Os.write(fd, data, offset, data.length - offset);
            } catch (ErrnoException error) {
                if (error.errno == OsConstants.EAGAIN) return 0;
                throw error;
            }
        }
    }
}
