package com.airsim.phonecontrol;

import android.content.Context;
import android.content.pm.PackageManager;
import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioPlaybackConfiguration;
import android.media.AudioRecord;
import android.media.AudioRecordingConfiguration;
import android.media.AudioTrack;
import android.media.MediaRecorder;
import android.os.Process;

import java.io.IOException;
import java.lang.reflect.Method;
import java.util.ArrayList;

/** Android 13+ only. The OS owns both loopback mixes; releasing the pair removes them. */
final class WeChatRedirect implements WeChatPump.Hardware {
    private final AudioManager audio;
    private final WeChatRoutes routes;
    private final Method receive, send, captureUid, capturePackage, playerUid, activePlayer;
    private AudioRecord down;
    private AudioTrack up;

    WeChatRedirect(Context context, AudioManager audio) throws Exception {
        if (Process.myUid() != 2000 || context.checkPermission("android.permission.CALL_AUDIO_INTERCEPTION",
                Process.myPid(), Process.myUid()) != PackageManager.PERMISSION_GRANTED)
            throw new SecurityException("系统未授予 Shizuku 通话音频重定向权限");
        if (context.checkPermission("android.permission.MODIFY_AUDIO_ROUTING", Process.myPid(), Process.myUid())
                != PackageManager.PERMISSION_GRANTED)
            throw new SecurityException("系统不允许确认微信音频归属");
        this.audio = audio;
        routes = new WeChatRoutes(audio, android.os.Build.VERSION.SDK_INT);
        // These platform methods are system APIs and absent on some OEM builds.
        // Resolve both directions and ownership visibility before changing any route.
        receive = AudioManager.class.getMethod("getCallDownlinkExtractionAudioRecord", AudioFormat.class);
        send = AudioManager.class.getMethod("getCallUplinkInjectionAudioTrack", AudioFormat.class);
        captureUid = AudioRecordingConfiguration.class.getMethod("getClientUid");
        capturePackage = AudioRecordingConfiguration.class.getMethod("getClientPackageName");
        playerUid = AudioPlaybackConfiguration.class.getMethod("getClientUid");
        activePlayer = AudioPlaybackConfiguration.class.getMethod("isActive");
    }

    @Override public WeChatCall current() throws Exception {
        if (audio.getMode() != AudioManager.MODE_IN_COMMUNICATION) return null;
        var captures = new ArrayList<WeChatCall.Capture>();
        for (AudioRecordingConfiguration config : audio.getActiveRecordingConfigurations()) {
            if (config.getClientAudioSource() != MediaRecorder.AudioSource.VOICE_COMMUNICATION) continue;
            captures.add(new WeChatCall.Capture((int) captureUid.invoke(config), config.getClientAudioSessionId(),
                    "com.tencent.mm".equals(capturePackage.invoke(config)), config.isClientSilenced(),
                    WeChatRoutes.remote(config.getAudioDevice())));
        }
        var players = new ArrayList<WeChatCall.Player>();
        for (AudioPlaybackConfiguration config : audio.getActivePlaybackConfigurations()) {
            int usage = config.getAudioAttributes().getUsage();
            if (usage != AudioAttributes.USAGE_VOICE_COMMUNICATION
                    && usage != AudioAttributes.USAGE_VOICE_COMMUNICATION_SIGNALLING) continue;
            if (!(boolean) activePlayer.invoke(config)) continue;
            players.add(new WeChatCall.Player((int) playerUid.invoke(config), routes.playerRemote(config)));
        }
        return WeChatCall.identify(audio.getMode() == AudioManager.MODE_IN_COMMUNICATION, captures, players);
    }

    private static AudioFormat format(int channels) {
        return new AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(8000).setChannelMask(channels).build();
    }

    private void requireVoIP() throws IOException {
        if (audio.getMode() != AudioManager.MODE_IN_COMMUNICATION) throw new IOException("微信语音通话已改变");
    }

    @Override public void start() throws Exception {
        requireVoIP();
        down = (AudioRecord) receive.invoke(audio, format(AudioFormat.CHANNEL_IN_MONO));
        requireVoIP();
        up = (AudioTrack) send.invoke(audio, format(AudioFormat.CHANNEL_OUT_MONO));
        requireVoIP();
        if (down.getState() != AudioRecord.STATE_INITIALIZED || up.getState() != AudioTrack.STATE_INITIALIZED
                || down.getSampleRate() != 8000 || up.getSampleRate() != 8000
                || down.getChannelCount() != 1 || up.getChannelCount() != 1)
            throw new IOException("系统不支持双向微信音频格式");
        down.startRecording();
        up.play();
    }

    @Override public boolean redirected() throws ReflectiveOperationException {
        return audio.getMode() == AudioManager.MODE_IN_COMMUNICATION
                && down.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING
                && up.getPlayState() == AudioTrack.PLAYSTATE_PLAYING
                && routes.endpointRemote(down) && routes.endpointRemote(up);
    }

    @Override public int extract(byte[] frame, int offset) {
        return down.read(frame, offset, frame.length - offset, AudioRecord.READ_NON_BLOCKING);
    }

    @Override public int inject(byte[] frame, int offset) {
        return up.write(frame, offset, frame.length - offset, AudioTrack.WRITE_NON_BLOCKING);
    }

    @Override public void close() {
        try {
            if (up != null) {
                try { up.pause(); up.flush(); } catch (RuntimeException ignored) {}
                up.release();
            }
        } finally {
            if (down != null) down.release();
        }
    }
}
