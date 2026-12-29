package com.airsim.bridge;

import android.media.AudioDeviceInfo;
import android.media.AudioTrack;
import android.os.SystemClock;
import java.io.IOException;
import java.util.Map;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.LongSupplier;
import java.util.function.Supplier;

/** One PCM owner, one writer. Never rebuild capture or change the selected Tx profile. */
final class UplinkPlayback implements AutoCloseable {
    private static final int MAX_REBUILDS = 2;
    private static final long ROUTE_GRACE_NS = 100_000_000L;
    private final PhoneAudioBridge.PlaybackTarget target;
    // A redirect endpoint belongs to VirtualHandsfree. It cannot be replaced
    // with an ordinary AudioTrack or released by this writer.
    private final Supplier<AudioTrack> factory;
    private final long started;
    private final LongSupplier clock;
    private AudioTrack track;
    private int rebinds, rebuilds;
    private boolean revoked, exhausted, recovering, verified, warned;
    private long retryAt, firstWrite;
    private int observedID = -2, observedType = -2;
    private String observedKind = "";

    UplinkPlayback(AudioTrack track, PhoneAudioBridge.PlaybackTarget target, Supplier<AudioTrack> factory,
                   long started, LongSupplier clock) {
        this.track = track;
        this.target = target;
        this.factory = factory;
        this.started = started;
        this.clock = clock;
    }

    boolean write(byte[] frame, int count, AtomicBoolean running)
            throws IOException, InterruptedException, TimeoutException {
        if (!live(running)) return false;
        if (track == null) {
            if (exhausted || clock.getAsLong() < retryAt) return false;
            replace("playback_create_failed", running);
            return false;
        }
        try {
            if (!PhoneAudioBridge.writeTrackFrame(track, frame, count, running, this::checkRoute)) return false;
            if (!live(running)) return false;
            checkRoute();
            if (firstWrite == 0) firstWrite = SystemClock.elapsedRealtime();
            if (recovering) {
                report("recovered", "none");
                recovering = exhausted = false;
            }
            checkHiddenRoute();
            return true;
        } catch (WrongRoute wrong) {
            if (factory == null) throw wrong;
            if (!live(running) || exhausted) return false;
            if (!revoked && rebinds < MAX_REBUILDS + 1 && target.sink() != null) {
                revoked = true;
                rebinds++;
                report("rebinding", "telephony_tx_route_lost");
                retryAt = clock.getAsLong() + ROUTE_GRACE_NS;
                try {
                    if (target.bind(track)) return false;
                } catch (RuntimeException ignored) { /* rebuild with the same target */ }
            } else if (revoked && clock.getAsLong() < retryAt) {
                return false;
            }
            replace("telephony_tx_route_lost", running);
        } catch (TimeoutException stalled) {
            if (factory == null) throw stalled;
            replace("playback_write_stalled", running);
        } catch (IOException | IllegalStateException failed) {
            if (factory == null) throw failed;
            replace("playback_write_failed", running);
        }
        // Do not replay the uncommitted suffix or count a partial write.
        return false;
    }

    private static boolean live(AtomicBoolean running) {
        return running.get() && !Thread.currentThread().isInterrupted();
    }

    private static final class WrongRoute extends IOException {
        WrongRoute() { super("playback left the selected Telephony Tx"); }
    }

    private void checkRoute() throws WrongRoute {
        AudioDeviceInfo device;
        try { device = track.getRoutedDevice(); }
        catch (SecurityException | UnsupportedOperationException hidden) { device = null; }
        // Some OEMs never expose a route. An already rejected track, however,
        // must show a real matching sink before that track can be reused.
        boolean valid = target.accepts(device) && (device != null || !revoked);
        int id = device == null ? -1 : device.getId();
        int type = device == null ? -1 : device.getType();
        String kind = device == null ? "unknown" : valid ? "telephony" : "other";
        if (id != observedID || type != observedType || !kind.equals(observedKind)) {
            observedID = id;
            observedType = type;
            observedKind = kind;
            verified = warned = false;
            PhoneAudioBridge.emit(started, "voice_tx_route_observed", Map.of(
                    "playback_route", target.route().name().toLowerCase(java.util.Locale.ROOT),
                    "device_id", id, "device_type", type, "telephony_sink", valid && device != null,
                    "route_kind", kind, "result", "observed"));
        }
        if (!valid) throw new WrongRoute();
        if (device != null && !verified) {
            verified = true;
            revoked = false;
            PhoneAudioBridge.emit(started, "voice_tx_route_verified",
                    Map.of("device_id", id, "device_type", type, "result", "ok"));
        }
    }

    boolean exhausted() { return exhausted; }

    void checkHiddenRoute() {
        if (!warned && PhoneAudioBridge.voiceTxRouteTimedOut(verified, firstWrite, SystemClock.elapsedRealtime())) {
            warned = true;
            PhoneAudioBridge.emit(started, "voice_tx_route_unverified", Map.of(
                    "playback_route", target.route().name().toLowerCase(java.util.Locale.ROOT), "result", "degraded"));
        }
    }

    private void replace(String code, AtomicBoolean running) {
        if (!live(running) || exhausted) return;
        if (rebuilds >= MAX_REBUILDS) {
            exhausted = true;
            report("exhausted", code);
            // Drop further input while keeping the RX socket alive. Never
            // retry a dead track, even if the carrier call lasts for hours.
            release();
            return;
        }
        rebuilds++;
        report("rebuilding", code);
        release();
        if (!live(running)) return;
        try {
            track = factory.get();
            if (track == null || track.getState() != AudioTrack.STATE_INITIALIZED || !target.bind(track)
                    || !live(running)) throw new IllegalStateException();
            track.play();
            if (track.getPlayState() != AudioTrack.PLAYSTATE_PLAYING) throw new IllegalStateException();
            revoked = verified = warned = false;
            observedKind = "";
            firstWrite = 0;
        } catch (RuntimeException | LinkageError failed) {
            release();
            retryAt = clock.getAsLong() + ROUTE_GRACE_NS;
            if (rebuilds >= MAX_REBUILDS) {
                exhausted = true;
                report("exhausted", "playback_create_failed");
            }
        }
    }

    private void report(String result, String code) {
        recovering = true;
        PhoneAudioBridge.emit(started, "voice_tx_recovery", Map.of(
                "result", result, "error_code", code, "rebuilds", rebuilds, "rebinds", rebinds));
    }

    private void release() {
        AudioTrack old = track;
        track = null;
        if (old == null) return;
        try {
            if (old.getPlayState() == AudioTrack.PLAYSTATE_PLAYING) old.stop();
        } catch (RuntimeException ignored) {
            // A dead AudioTrack may reject stop; it must still be released.
        } finally {
            old.release();
        }
    }

    @Override public void close() {
        if (factory != null) release();
    }
}
