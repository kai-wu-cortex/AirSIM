package com.airsim.bridge;

import android.content.Context;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.AudioTrack;
import android.os.Build;
import android.os.Looper;
import android.os.Process;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;

/**
 * Software hands-free endpoint for an already authorised PSTN call. No Bluetooth
 * device is registered. The OS must support and allow both call-redirection APIs.
 */
public final class VirtualHandsfree {
    interface Platform {
        boolean permitted() throws Exception;
        boolean inCarrierCall();
        boolean supported() throws Exception;
        AudioRecord downlink() throws Exception;
        AudioTrack uplink() throws Exception;
    }

    record Opened(AudioRecord record, AudioTrack track, String result, PCMPlaybackProfile profile,
                  PhoneAudioBridge.PlaybackRoute route) implements AutoCloseable {
        boolean ready() { return record != null && track != null; }
        @Override public void close() {
            try {
                if (track != null) {
                    try { if (track.getPlayState() == AudioTrack.PLAYSTATE_PLAYING) track.stop(); }
                    finally { track.release(); }
                }
            } finally {
                if (record != null) {
                    try { if (record.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING) record.stop(); }
                    finally { record.release(); }
                }
            }
        }
    }

    private static Opened failed(String reason) { return new Opened(null, null, reason, null, null); }

    /** Capability check only. It never creates a recording or playback endpoint. */
    public static String probe(Context context) {
        if (Build.VERSION.SDK_INT < 33) return "sdk";
        try {
            return probe(new AndroidPlatform(context));
        } catch (RuntimeException | LinkageError unavailable) { return "context"; }
    }

    static String probe(Platform platform) {
        try {
            if (!platform.permitted()) return "permission";
            return platform.supported() ? "available" : "unsupported";
        } catch (SecurityException denied) { return "permission"; }
        catch (ReflectiveOperationException | LinkageError missing) { return "api"; }
        catch (Exception unavailable) { return "context"; }
    }

    static Opened open(BridgeProtocol.Mode mode) {
        if (Build.VERSION.SDK_INT < 33) return failed("sdk");
        try {
            return open(context().get(600, TimeUnit.MILLISECONDS), mode);
        } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
            return failed("interrupted");
        } catch (Exception | LinkageError unavailable) {
            return failed("context");
        }
    }

    static Opened open(Platform platform) {
        return open(platform, BridgeProtocol.Mode.HANDSFREE);
    }

    static Opened open(Platform platform, BridgeProtocol.Mode mode) {
        if (mode != BridgeProtocol.Mode.HANDSFREE && mode != BridgeProtocol.Mode.HANDSFREE_MIXED)
            return failed("rejected");
        AudioRecord rx = null;
        AudioTrack tx = null;
        boolean transferred = false;
        try {
            if (!platform.permitted()) return failed("permission");
            if (!platform.inCarrierCall()) return failed("mode");
            if (!platform.supported()) return failed("unsupported");
            rx = platform.downlink();
            if (rx == null || rx.getState() != AudioRecord.STATE_INITIALIZED) return failed("capture");
            PhoneAudioBridge.PlaybackTarget target = null;
            PCMPlaybackProfile profile;
            if (mode == BridgeProtocol.Mode.HANDSFREE_MIXED) {
                var attributes = PhoneAudioBridge.playbackAttributes();
                target = PhoneAudioBridge.playbackTarget(attributes);
                if (target.route() == PhoneAudioBridge.PlaybackRoute.UNSUPPORTED) return failed("tx_route");
                var endpoint = PhoneAudioBridge.compatibleUplink(attributes, target);
                tx = endpoint.track();
                profile = endpoint.profile();
            } else {
                tx = platform.uplink();
                profile = new PCMPlaybackProfile(8000, 1, BridgeProtocol.FRAME_BYTES);
            }
            if (tx == null || tx.getState() != AudioTrack.STATE_INITIALIZED) return failed("playback");
            if (target != null && !target.bind(tx)) return failed("tx_route");
            rx.startRecording();
            if (rx.getRecordingState() != AudioRecord.RECORDSTATE_RECORDING) return failed("capture");
            tx.play();
            if (tx.getPlayState() != AudioTrack.PLAYSTATE_PLAYING) return failed("playback");
            if (target != null && !target.accepts(tx.getRoutedDevice())) return failed("tx_route");
            if (!platform.inCarrierCall()) return failed("ended");
            transferred = true;
            return new Opened(rx, tx, "active", profile,
                    target == null ? PhoneAudioBridge.PlaybackRoute.CALL_REDIRECT : target.route());
        } catch (SecurityException denied) {
            return failed("permission");
        } catch (ReflectiveOperationException | LinkageError missing) {
            return failed("api");
        } catch (Exception rejected) {
            return failed("rejected");
        } finally {
            if (!transferred) new Opened(rx, tx, "rollback", null, null).close();
        }
    }

    // app_process has no Application. Only initialise a framework context for
    // a requested session and keep its Looper alive for AudioManager callbacks.
    private static volatile Context shellContext;
    private static FutureTask<Platform> contextTask;

    /** Never use the framework's "android" identity for a shell or root audio track. */
    static Context playbackContext() {
        int uid = Process.myUid();
        String pkg = ShellAttributionContext.packageNameForUid(uid);
        if (pkg == null) return null;
        Context candidate = shellContext;
        if (candidate != null) {
            try {
                var source = candidate.getAttributionSource();
                if (pkg.equals(candidate.getPackageName()) && pkg.equals(candidate.getOpPackageName())
                        && source != null && uid == source.getUid() && pkg.equals(source.getPackageName()))
                    return candidate;
            } catch (RuntimeException | LinkageError unavailable) {
                // An OEM Context may be only partly initialized. Do not retry AudioTrack.build().
            }
        }
        // Direct PCM, a timed-out hands-free setup, or a rejected framework lookup.
        // Do not start ActivityThread just to obtain the playback attribution.
        return new ShellAttributionContext();
    }

    private static Context resolveShellAppContext(Class<?> activityThread, Object thread, Context systemContext) {
        if (!"com.android.shell".equals(ShellAttributionContext.packageNameForUid(Process.myUid()))) return null;
        try {
            android.content.pm.ApplicationInfo info =
                    systemContext.getPackageManager().getApplicationInfo("com.android.shell", 0);
            Class<?> compatType = Class.forName("android.content.res.CompatibilityInfo");
            Object compat = compatType.getField("DEFAULT_COMPATIBILITY_INFO").get(null);
            Object loadedApk = activityThread.getMethod("getPackageInfoNoCheck",
                    android.content.pm.ApplicationInfo.class, compatType).invoke(thread, info, compat);
            Method createApp = Class.forName("android.app.ContextImpl")
                    .getDeclaredMethod("createAppContext", activityThread, loadedApk.getClass());
            createApp.setAccessible(true);
            return (Context) createApp.invoke(null, thread, loadedApk);
        } catch (Exception | LinkageError fallback) {
            return null;
        }
    }

    private static synchronized FutureTask<Platform> context() {
        if (contextTask == null) {
            contextTask = new FutureTask<>(() -> {
                if (Looper.getMainLooper() == null) Looper.prepareMainLooper();
                else if (Looper.myLooper() == null) Looper.prepare();
                Class<?> type = Class.forName("android.app.ActivityThread");
                Object thread = type.getMethod("currentActivityThread").invoke(null);
                if (thread == null) thread = type.getMethod("systemMain").invoke(null);
                Context system = (Context) type.getMethod("getSystemContext").invoke(thread);
                Context app = resolveShellAppContext(type, thread, system);
                shellContext = app;
                // The system context remains usable for framework service lookup only.
                return new AndroidPlatform(app != null ? app : system);
            });
            Thread worker = new Thread(() -> {
                contextTask.run();
                if (Looper.myLooper() != null) Looper.loop();
            }, "airsim-handsfree-context");
            worker.setDaemon(true);
            worker.start();
        }
        return contextTask;
    }

    private static final class AndroidPlatform implements Platform {
        private final Context context;
        private final AudioManager audio;
        private Method receive, send;

        AndroidPlatform(Context context) {
            this.context = context;
            audio = context.getSystemService(AudioManager.class);
        }
        public boolean permitted() {
            return context.checkPermission("android.permission.CALL_AUDIO_INTERCEPTION",
                    Process.myPid(), Process.myUid()) == android.content.pm.PackageManager.PERMISSION_GRANTED;
        }
        public boolean inCarrierCall() { return audio != null && audio.getMode() == AudioManager.MODE_IN_CALL; }
        public boolean supported() throws Exception {
            // Resolve both factories before opening either endpoint. Never bypass OS checks.
            receive = AudioManager.class.getMethod("getCallDownlinkExtractionAudioRecord", AudioFormat.class);
            send = AudioManager.class.getMethod("getCallUplinkInjectionAudioTrack", AudioFormat.class);
            return Boolean.TRUE.equals(invoke(AudioManager.class.getMethod("isPstnCallAudioInterceptable")));
        }
        private Object invoke(Method method, Object... args) throws Exception {
            try { return method.invoke(audio, args); }
            catch (InvocationTargetException error) {
                if (error.getCause() instanceof Exception cause) throw cause;
                throw error;
            }
        }
        private static AudioFormat format(int channel) {
            return new AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(8000).setChannelMask(channel).build();
        }
        public AudioRecord downlink() throws Exception {
            return (AudioRecord)invoke(receive, format(AudioFormat.CHANNEL_IN_MONO));
        }
        public AudioTrack uplink() throws Exception {
            return (AudioTrack)invoke(send, format(AudioFormat.CHANNEL_OUT_MONO));
        }
    }
}
