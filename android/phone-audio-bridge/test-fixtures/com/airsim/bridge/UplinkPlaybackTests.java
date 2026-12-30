package com.airsim.bridge;

import android.media.AudioDeviceInfo;
import android.media.AudioTrack;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicLong;
import static com.airsim.bridge.HandsfreeTests.check;

/** A real route change, a hidden route and a stalled sink are distinct faults. */
final class UplinkPlaybackTests {
    private static final AudioDeviceInfo PHONE = new AudioDeviceInfo();
    private static final AudioDeviceInfo SPEAKER = new AudioDeviceInfo(false, 2, 9);
    private static final byte[] FRAME = new byte[320];
    private static final PhoneAudioBridge.PlaybackTarget TARGET = new PhoneAudioBridge.PlaybackTarget(
            PhoneAudioBridge.PlaybackRoute.TELEPHONY_DEVICE, PHONE);

    private static class Track extends AudioTrack {
        AudioDeviceInfo route = PHONE;
        int binds, writes, releases;
        boolean rebind, fail, partial;
        public AudioDeviceInfo getRoutedDevice() { return route; }
        public boolean setPreferredDevice(AudioDeviceInfo sink) {
            check(sink == PHONE, "changed selected phone port");
            binds++;
            if (rebind) route = PHONE;
            return true;
        }
        public int write(byte[] data, int offset, int count, int mode) {
            check(mode == 1 && TARGET.accepts(route), "blocking or wrong destination");
            writes++;
            if (partial) { route = SPEAKER; return 160; }
            return fail ? -6 : count;
        }
        public void release() { check(++releases == 1, "released twice"); }
    }

    static void run() throws Exception {
        var running = new AtomicBoolean(true);
        var now = new AtomicLong(0);
        Track original = new Track();
        try (var playback = new UplinkPlayback(original, TARGET,
                () -> { throw new AssertionError("unnecessary rebuild"); }, 0, now::get)) {
            for (int i = 0; i < 750; i++) {
                if (i == 50) { original.route = SPEAKER; original.rebind = true; }
                if (i == 600) original.route = null;
                playback.write(FRAME, 320, running);
                now.addAndGet(20_000_000L);
            }
            check(original.binds == 1 && original.writes >= 749, "failed to rebind or rejected hidden route");
        }
        check(original.releases == 1, "ordinary track leaked");
        for (var invalid : new AudioDeviceInfo[]{SPEAKER, new AudioDeviceInfo(true), new AudioDeviceInfo(false,18,42)}) {
            Track bad = new Track();
            bad.route = invalid;
            Track good = new Track();
            try (var playback = new UplinkPlayback(bad, TARGET, () -> good, 0, now::get)) {
                check(!playback.write(FRAME, 320, running), "bad destination counted as delivered");
                bad.route = null;
                now.addAndGet(200_000_000L);
                playback.write(FRAME, 320, running);
                check(playback.write(FRAME, 320, running) && bad.writes == 0
                        && bad.releases == 1 && good.binds == 1, "replacement sink not validated");
            }
            check(good.releases == 1, "replacement leaked");
        }
        Track partial = new Track();
        partial.partial = true;
        try (var playback = new UplinkPlayback(partial, TARGET, Track::new, 0, now::get)) {
            check(!playback.write(FRAME, 320, running) && partial.writes == 1, "replayed partial frame");
        }
        Track drift = new Track() {
            @Override public int write(byte[] data, int offset, int count, int mode) {
                int written = super.write(data, offset, count, mode);
                route = SPEAKER;
                return written;
            }
        };
        try (var playback = new UplinkPlayback(drift, TARGET, Track::new, 0, now::get)) {
            check(!playback.write(FRAME, 320, running) && drift.binds == 1,
                    "a full write followed by route loss was reported as verified");
            now.addAndGet(20_000_000L);
            check(!playback.write(FRAME, 320, running) && drift.writes == 1,
                    "continued sending during route recovery grace");
        }
        Track hidden = new Track() {
            @Override public AudioDeviceInfo getRoutedDevice() { throw new SecurityException("hidden"); }
        };
        var vendor = new PhoneAudioBridge.PlaybackTarget(PhoneAudioBridge.PlaybackRoute.SAMSUNG_TAG, null);
        try (var playback = new UplinkPlayback(hidden, vendor,
                () -> { throw new AssertionError("rebuilt a hidden vendor route"); }, 0, now::get)) {
            check(playback.write(FRAME, 320, running) && hidden.binds == 0, "lost Samsung tag route");
        }
        Track blocked = new Track() {
            @Override public int write(byte[] data, int offset, int count, int mode) {
                if (mode != 1) throw new AssertionError("blocking write");
                // Each tiny advancement resets the consecutive-zero counter.
                return ++writes % 10 == 0 ? 2 : 0;
            }
        };
        Track fresh = new Track();
        try (var playback = new UplinkPlayback(blocked, TARGET, () -> fresh, 0, now::get)) {
            check(!playback.write(FRAME, 320, running) && blocked.writes > 10
                    && blocked.releases == 1 && fresh.writes == 0, "partial trickle escaped deadline or replayed");
            check(playback.write(FRAME, 320, running) && fresh.writes == 1, "new frame did not resume");
        }
        Track rejected = new Track() {
            @Override public boolean setPreferredDevice(AudioDeviceInfo sink) { return false; }
        };
        Track lost = new Track();
        lost.fail = true;
        int[] attempts = {0};
        try (var playback = new UplinkPlayback(lost, TARGET, () -> {
            if (++attempts[0] == 1) return rejected;
            throw new IllegalStateException("vendor track creation failed");
        }, 0, now::get)) {
            for (int i = 0; i < 20; i++) {
                check(!playback.write(FRAME, 320, running), "wrote after failed replacement");
                now.addAndGet(20_000_000L);
            }
            check(attempts[0] == 2 && rejected.releases == 1 && rejected.writes == 0 && running.get(),
                    "rejected replacement leaked, repeated indefinitely, or stopped RX");
        }
        Track[] broken = {new Track(), new Track(), new Track()};
        for (var track : broken) track.fail = true;
        int[] created = {0};
        try (var playback = new UplinkPlayback(broken[0], TARGET, () -> broken[++created[0]], 0, now::get)) {
            for (int i = 0; i < 750; i++) {
                check(!playback.write(FRAME, 320, running), "reported failed frame as delivered");
                now.addAndGet(20_000_000L);
            }
            check(created[0] == 2 && running.get(), "rebuild loop or capture torn down");
        }
        for (var track : broken) check(track.releases == 1 && track.writes == 1, "retried dead track");
        Track revoked = new Track();
        revoked.route = SPEAKER;
        try (var playback = new UplinkPlayback(revoked, TARGET, Track::new, 0, now::get)) {
            check(!playback.write(FRAME, 320, new AtomicBoolean(false)) && revoked.binds == 0, "revived old owner");
        }
    }
}
