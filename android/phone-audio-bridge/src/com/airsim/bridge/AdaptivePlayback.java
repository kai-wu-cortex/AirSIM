package com.airsim.bridge;

import android.media.AudioAttributes;
import android.media.AudioDeviceInfo;
import android.media.AudioTrack;
import java.io.IOException;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicBoolean;

import static com.airsim.bridge.AudioRoutePlan.Tx;
import static com.airsim.bridge.PhoneAudioBridge.*;

/**
 * One writer owns the entire Tx ladder. Rebind/rebuild the current route first, then move
 * forward once. Never replay a partially written frame or restart the transport or Rx.
 */
final class AdaptivePlayback implements AutoCloseable {
    private final List<Tx> paths;
    private final AudioDeviceInfo sink;
    private final boolean redmi9;
    private final long started;
    private final int pinnedRate;
    private int next;
    private Tx current = Tx.NONE;
    private UplinkPlayback writer;
    private PCMPlaybackProfile profile;
    private PCMPlaybackConverter converter;
    private byte[] converted;

    private AdaptivePlayback(List<Tx> paths, AudioDeviceInfo sink, boolean redmi9, long started, int pinnedRate) {
        this.paths = paths;
        this.sink = sink;
        this.redmi9 = redmi9;
        this.started = started;
        this.pinnedRate = pinnedRate;
    }

    // The legacy handshake and virtual handsfree keep their existing endpoint ownership.
    static AdaptivePlayback fixed(UplinkPlayback writer, PCMPlaybackProfile profile) {
        var result = new AdaptivePlayback(List.of(), null, false, 0, 0);
        result.attach(writer, profile);
        return result;
    }

    static AdaptivePlayback open(AudioRoutePlan plan, boolean redmi9, long started, int pinnedRate)
            throws IOException, InterruptedException {
        boolean tagged = !redmi9 && tryAddSamsungVoiceTxTag(playbackAttributes());
        AudioDeviceInfo sink = null;
        try { sink = findTelephonyDevice(false); }
        catch (IllegalStateException unavailable) {
            if (!tagged) throw unavailable;
        }
        var result = new AdaptivePlayback(plan.order(tagged, sink != null, redmi9), sink, redmi9, started, pinnedRate);
        if (!result.advance(new AtomicBoolean(true))) {
            if (Thread.currentThread().isInterrupted()) throw new InterruptedException();
            if (result.paths.isEmpty()) throw new IOException("no Telephony Tx");
            // An exposed endpoint can reject the track or its requested format.
            // Preserve that distinction from a ROM that never advertised a Tx path.
            throw new AudioStartupFailure("bind_uplink_route", new IOException("Telephony Tx candidates rejected"));
        }
        return result;
    }

    private void attach(UplinkPlayback writer, PCMPlaybackProfile format) {
        this.writer = writer;
        profile = format;
        converter = format.converted() ? new PCMPlaybackConverter(format) : null;
        converted = converter == null ? null : new byte[format.frameBytes()];
    }

    Tx current() { return current; }
    PCMPlaybackProfile profile() { return profile; }
    int hint() { return AudioRoutePlan.encode(current, pinnedRate, false); }

    void checkHiddenRoute() {
        if (writer != null) writer.checkHiddenRoute();
    }

    boolean write(byte[] frame, AtomicBoolean running)
            throws IOException, InterruptedException, TimeoutException {
        if (writer == null || !running.get() || Thread.currentThread().isInterrupted()) return false;
        int count = converter == null ? frame.length : converter.convert(frame, frame.length, converted);
        if (writer.write(converter == null ? frame : converted, count, running)) return true;
        if (writer.exhausted() && current != Tx.NONE && running.get()) {
            // The next call to write() will use a fresh converter, never the failed frame.
            close();
            advance(running);
        }
        return false;
    }

    private boolean advance(AtomicBoolean running) throws InterruptedException {
        while (next < paths.size() && running.get() && !Thread.currentThread().isInterrupted()) {
            Tx candidate = paths.get(next++);
            try {
                if (start(candidate, running)) {
                    boolean changed = current != Tx.NONE;
                    current = candidate;
                    if (changed) announce("selected");
                    return true;
                }
            } catch (IllegalArgumentException | IllegalStateException | UnsupportedOperationException rejected) {
                // Format and endpoint admission failures are local to this candidate.
                // Never consume a SecurityException, a cancellation, or a transport error.
            }
            emit(started, "adaptive_attempt", java.util.Map.of("path", name(candidate), "result", "rejected"));
        }
        if (running.get() && !Thread.currentThread().isInterrupted()) announce("exhausted");
        return false;
    }

    private static String name(Tx tx) { return tx.name().toLowerCase(Locale.ROOT); }

    void announce(String result) {
        emit(started, "adaptive_path", java.util.Map.of(
                "path", name(current), "hint", hint(), "result", result,
                "playback_rate", profile == null ? 0 : profile.rate(),
                "playback_channels", profile == null ? 0 : profile.channels()));
    }

    private boolean start(Tx candidate, AtomicBoolean running) throws InterruptedException {
        boolean tag = candidate == Tx.SAMSUNG;
        boolean incall = candidate == Tx.INCALL;
        var attrs = playbackAttributes();
        if (tag && !tryAddSamsungVoiceTxTag(attrs)) return false;
        if (incall) attrs.setUsage(AudioAttributes.USAGE_MEDIA);
        var target = new PlaybackTarget(tag ? PlaybackRoute.SAMSUNG_TAG : PlaybackRoute.TELEPHONY_DEVICE,
                tag ? null : sink, incall);
        PCMPlaybackProfile format = candidate == Tx.NATIVE
                ? alternateFormat() : selectPlayback(target.sink(), redmi9);
        if (format == null) return false;
        AudioAttributes attributes = attrs.build();
        AudioTrack track = createPlayback(attributes, format);
        var opened = new UplinkPlayback(track, target, () -> createPlayback(attributes, format),
                started, System::nanoTime);
        try {
            if (track.getState() != AudioTrack.STATE_INITIALIZED || !target.bind(track) || !running.get()) return false;
            track.play();
            if (track.getPlayState() != AudioTrack.PLAYSTATE_PLAYING) return false;
            if (incall && !confirmTelephony(track, target, format, running)) return false;
            if (!running.get() || Thread.currentThread().isInterrupted()) return false;
            attach(opened, format);
            return true;
        } finally {
            if (writer != opened) opened.close();
        }
    }

    // A media-backed in-call track may otherwise reach the speaker. Only prime with digital
    // silence. Real frames require an observed, matching TYPE_TELEPHONY sink on every write.
    private static boolean confirmTelephony(AudioTrack track, PlaybackTarget target,
            PCMPlaybackProfile format, AtomicBoolean running) throws InterruptedException {
        if (target.accepts(track.getRoutedDevice())) return true;
        byte[] zero = new byte[format.frameBytes()];
        if (!running.get() || track.write(zero, 0, zero.length, AudioTrack.WRITE_NON_BLOCKING) < 0) return false;
        for (int i = 0; i < 6 && running.get(); i++) {
            Thread.sleep(10);
            if (target.accepts(track.getRoutedDevice())) return true;
        }
        return false;
    }

    // Only try advertised native PCM16 rates, or the original framework conversion path.
    private PCMPlaybackProfile alternateFormat() {
        PCMPlaybackProfile first = selectPlayback(sink, false);
        if (first.converted()) return PCMPlaybackProfile.required(8000, 1, PhoneAudioBridge::playbackBuffer);
        int[] rates = sink.getSampleRates();
        if (rates == null) return null;
        var nativeFormat = PCMPlaybackProfile.select(false, java.util.Arrays.stream(rates)
                .filter(rate -> rate != 8000).toArray(), sink.getChannelCounts(), sink.getEncodings(),
                PhoneAudioBridge::playbackBuffer);
        return nativeFormat.converted() ? nativeFormat : null;
    }

    void clearBuffer() {
        if (converted != null) java.util.Arrays.fill(converted, (byte) 0);
    }

    @Override public void close() {
        clearBuffer();
        if (writer != null) writer.close();
        writer = null;
    }
}
