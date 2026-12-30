package com.airsim.phonecontrol;

import java.io.Closeable;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.EOFException;
import java.io.IOException;
import java.util.concurrent.Executor;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.locks.LockSupport;

final class CloudPCMMediaPump implements Closeable {
    interface Sender { void send(byte[] frame) throws Exception; }
    interface Failure { void failed(Exception error); }
    private final InputStream capture;
    private final OutputStream playback;
    private final Sender sender;
    private final Failure failure;
    private final Executor executor;
    private final boolean receiveOnly;
    private final CloudPCMAudioQueue outgoing = new CloudPCMAudioQueue(false);
    private final CloudPCMAudioQueue incoming;
    private final AtomicBoolean running = new AtomicBoolean(true);
    private final AtomicBoolean started = new AtomicBoolean();
    private volatile long sendingSince, playingSince;
    private volatile PCMRelayTelemetry.Session telemetry;
    private final PCMRelayTelemetry.Playout playout = new PCMRelayTelemetry.Playout();
    private volatile boolean held;
    private volatile long playoutEpoch;
    private volatile java.util.concurrent.atomic.AtomicLong diagnosticDown, diagnosticUp;
    void observe(PCMRelayTelemetry.Session session, java.util.concurrent.atomic.AtomicLong down, java.util.concurrent.atomic.AtomicLong up) {
        telemetry = session; diagnosticDown = down; diagnosticUp = up;
        if (session != null && !receiveOnly) session.playout = playout;
    }

    CloudPCMMediaPump(InputStream capture, OutputStream playback, Sender sender,
                      Failure failure, Executor executor) {
        this(capture, playback, sender, failure, executor, false);
    }
    CloudPCMMediaPump(InputStream capture, OutputStream playback, Sender sender,
                      Failure failure, Executor executor, boolean receiveOnly) {
        this(capture, playback, sender, failure, executor, receiveOnly, CloudPCMAudioQueue.Policy.automatic());
    }
    CloudPCMMediaPump(InputStream capture, OutputStream playback, Sender sender,
                      Failure failure, Executor executor, boolean receiveOnly, CloudPCMAudioQueue.Policy policy) {
        this.incoming = new CloudPCMAudioQueue(true, policy);
        this.receiveOnly = receiveOnly;
        this.capture = capture; this.playback = playback; this.sender = sender;
        this.failure = failure; this.executor = executor;
    }
    void start() {
        if (!running.get() || !started.compareAndSet(false, true)) return;
        executor.execute(this::capture);
        executor.execute(() -> paced(true));
        if (!receiveOnly) executor.execute(() -> paced(false));
        executor.execute(this::watchdog);
    }
    void setHeld(boolean value) {
        synchronized (incoming) {
            if (held == value) return;
            held = value;
            playoutEpoch++;
            incoming.clear(); // never replay audio from before hold
        }
    }
    boolean receive(byte[] pcm) {
        if (receiveOnly || pcm.length == 0 || pcm.length % 320 != 0) return false;
        synchronized (incoming) {
            if (held || !running.get()) return false;
            long now = nowMillis();
            for (int offset = 0; offset < pcm.length; offset += 320) {
                for (int i = offset; i < offset + 320; ++i) {
                    if (pcm[i] != 0) { playout.signalFrames++; break; }
                }
                incoming.offer(java.util.Arrays.copyOfRange(pcm, offset, offset + 320), now);
            }
            if (diagnosticUp != null) diagnosticUp.addAndGet(pcm.length);
            return true;
        }
    }
    private void capture() {
        byte[] frame = new byte[320];
        int offset = 0;
        try {
            while (running.get()) {
                int count = capture.read(frame, offset, frame.length - offset);
                if (count < 0) throw new EOFException("Cloud PCM capture closed");
                offset += count;
                if (offset == frame.length) {
                    outgoing.offer(frame, nowMillis());
                    offset = 0;
                }
            }
        } catch (Exception error) { fail(error); }
    }
    private void paced(boolean network) {
        long tick = System.nanoTime();
        try {
            while (running.get() && !Thread.currentThread().isInterrupted()) {
                long epoch = playoutEpoch;
                byte[] frame = (network ? outgoing : incoming).poll(nowMillis());
                long startedAt = System.nanoTime();
                if (frame != null && running.get()) {
                    if (network) {
                        sendingSince = System.nanoTime();
                        try { sender.send(frame); if (diagnosticDown != null) diagnosticDown.addAndGet(frame.length); } finally { sendingSince = 0; }
                    } else if (!held && epoch == playoutEpoch) {
                        boolean original = !incoming.lastPollConcealed();
                        if (original) playout.dequeuedFrames++;
                        playingSince = System.nanoTime();
                        try {
                            playback.write(frame);
                            if (original) playout.socketFrames++;
                        } finally { playingSince = 0; }
                    }
                }
                tick = CloudPCMAudioQueue.nextTickNanos(tick, startedAt, System.nanoTime());
                long wait;
                while (running.get() && !Thread.currentThread().isInterrupted()
                        && (wait = tick - System.nanoTime()) > 0) LockSupport.parkNanos(wait);
            }
        } catch (Exception error) { fail(error); }
    }
    private void watchdog() {
        long lastStats = System.nanoTime();
        while (running.get() && !Thread.currentThread().isInterrupted()) {
            long now = System.nanoTime();
            long sending = sendingSince, playing = playingSince;
            if ((sending != 0 && now - sending > 2_000_000_000L)
                    || (playing != 0 && now - playing > 2_000_000_000L)) {
                fail(new IOException("Cloud PCM write stalled"));
                return;
            }
            if (now - lastStats >= 5_000_000_000L) {
                BridgeLog.info("cloud_pcm_quality tx_queue=" + outgoing.size()
                        + " tx_drop=" + outgoing.droppedFrames() + " rx_queue=" + incoming.size()
                        + " rx_target_ms=" + incoming.targetFrames() * 20
                        + " rx_drop=" + incoming.droppedFrames() + " underruns=" + incoming.underruns()
                        + " concealed=" + incoming.concealedFrames()
                        + " held=" + held + " rx_signal=" + playout.signalFrames
                        + " rx_dequeued=" + playout.dequeuedFrames + " pcm_socket_tx=" + playout.socketFrames);
                lastStats = now;
            }
            LockSupport.parkNanos(100_000_000L);
        }
    }
    private static long nowMillis() { return System.nanoTime() / 1_000_000L; }
    private void fail(Exception error) {
        if (!running.compareAndSet(true, false)) return;
        PCMRelayTelemetry.failed(telemetry); PCMRelayTelemetry.end(telemetry);
        closeIO();
        failure.failed(error);
    }
    int pendingCaptureFrames() { return outgoing.size(); }
    @Override public void close() {
        PCMRelayTelemetry.end(telemetry);
        if (running.getAndSet(false)) closeIO();
    }
    private void closeIO() {
        try { capture.close(); } catch (Exception ignored) {}
        try { playback.close(); } catch (Exception ignored) {}
        outgoing.clear(); incoming.clear();
    }
}
