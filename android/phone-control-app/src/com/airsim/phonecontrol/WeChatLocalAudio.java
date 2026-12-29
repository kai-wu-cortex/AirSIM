package com.airsim.phonecontrol;

import android.os.ParcelFileDescriptor;
import android.system.Os;
import android.system.OsConstants;

import java.io.EOFException;
import java.io.IOException;
import java.util.concurrent.atomic.AtomicBoolean;

/** This socket pair is private to the APK and its authorized Shizuku user service. */
final class WeChatLocalAudio implements WeChatStream.Audio {
    private final ParcelFileDescriptor local;
    private final AtomicBoolean closed = new AtomicBoolean();

    WeChatLocalAudio(PrivilegedBridgeClient service, String owner) throws Exception {
        var pair = ParcelFileDescriptor.createSocketPair();
        local = pair[0];
        try (var remote = pair[1]) {
            if (!"ok".equals(service.weChatAudio(owner, remote))) throw new IOException("Shizuku 未启动接力");
        } catch (Exception e) {
            close();
            throw e;
        }
    }

    @Override public void awaitReady() throws Exception {
        byte[] ack = new byte[1];
        readDown(ack);
        if (ack[0] != 1) throw new IOException("未能确认微信音频路由");
    }

    @Override public void readDown(byte[] frame) throws Exception {
        for (int offset = 0; offset < frame.length;) {
            if (closed.get()) throw new EOFException();
            int n = Os.read(local.getFileDescriptor(), frame, offset, frame.length - offset);
            if (n <= 0) throw new EOFException();
            offset += n;
        }
    }

    @Override public void writeUp(byte[] frame) throws Exception {
        for (int offset = 0; offset < frame.length;) {
            if (closed.get()) throw new EOFException();
            int n = Os.write(local.getFileDescriptor(), frame, offset, frame.length - offset);
            if (n <= 0) throw new EOFException();
            offset += n;
        }
    }

    @Override public void close() throws IOException {
        if (!closed.compareAndSet(false, true)) return;
        try { Os.shutdown(local.getFileDescriptor(), OsConstants.SHUT_RDWR); }
        catch (android.system.ErrnoException ignored) {}
        finally { local.close(); }
    }
}
