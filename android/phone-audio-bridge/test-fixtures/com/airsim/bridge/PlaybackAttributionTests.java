package com.airsim.bridge;

import android.content.AttributionSource;
import android.content.Context;
import android.content.ContextWrapper;
import android.media.AudioTrack;
import android.os.Build;
import android.os.Process;

/** Exercise the real standard/mixed uplink factory, without a running Android framework. */
public final class PlaybackAttributionTests {
    private static int checks;

    private static Context play() {
        var target = new PhoneAudioBridge.PlaybackTarget(PhoneAudioBridge.PlaybackRoute.SAMSUNG_TAG, null);
        var endpoint = PhoneAudioBridge.compatibleUplink(PhoneAudioBridge.playbackAttributes(), target);
        endpoint.track().release();
        return AudioTrack.lastContext;
    }

    private static void check(boolean ok, String message) {
        if (!ok) throw new AssertionError(message);
        checks++;
    }

    public static void main(String[] args) throws Exception {
        var cache = VirtualHandsfree.class.getDeclaredField("shellContext");
        cache.setAccessible(true);
        Context valid = new ContextWrapper(new ShellAttributionContext());
        cache.set(null, valid);
        for (int sdk : new int[]{29, 30, 31, 32, 33}) {
            Build.VERSION.SDK_INT = sdk;
            check(play() == null, "old SDK used the API 34 track method");
        }
        for (int sdk : new int[]{34, 35, 36, 37}) {
            Build.VERSION.SDK_INT = sdk;
            Process.uid = 2000;
            cache.set(null, valid);
            check(play() == valid, "valid resolved shell Context discarded");
            for (Context broken : new Context[]{null, new ContextWrapper(valid) {
                @Override public String getOpPackageName() { return "android"; }
            }, new ContextWrapper(valid) {
                @Override public AttributionSource getAttributionSource() {
                    return new AttributionSource.Builder(1000).setPackageName("android").build();
                }
            }, new ContextWrapper(valid) {
                @Override public AttributionSource getAttributionSource() { throw new IllegalStateException("OEM"); }
            }}) {
                cache.set(null, broken);
                for (int uid : new int[]{2000, 102000, 0}) {
                    Process.uid = uid;
                    Context c = play();
                    String pkg = uid == 0 ? "root" : "com.android.shell";
                    check(c != null && c != broken && pkg.equals(c.getOpPackageName())
                            && c.getAttributionSource().getUid() == uid
                            && pkg.equals(c.getAttributionSource().getPackageName()) && c.getDeviceId() == 0,
                            "missing or invalid fallback for SDK " + sdk + " UID " + uid);
                }
            }
            cache.set(null, valid);
            for (int uid : new int[]{10042, -1}) {
                Process.uid = uid;
                check(play() == null, "unexpected attribution for ordinary process");
            }
        }
        cache.set(null, null);
        Process.uid = 2000;
        AudioTrack.denied = new SecurityException("permission denied");
        int attempts = AudioTrack.contextCalls;
        try { play(); throw new AssertionError("playback denial ignored"); }
        catch (SecurityException denied) {
            check(denied == AudioTrack.denied && AudioTrack.contextCalls == attempts + 1,
                    "playback permission failure retried");
        }
        check(AudioTrack.live == 0, "playback test leaked a track");
        System.out.println("PlaybackAttributionTests passed: " + checks + " checks");
    }
}
