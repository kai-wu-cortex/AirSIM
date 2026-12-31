package com.airsim.bridge;

import android.media.AudioRecord;
import android.os.Build;
import android.os.Process;

/** Builder-path capture source fallback on Android 12+ shell attribution. */
public final class CaptureAttributionFallbackTests {
    private static int checks;
    private static void check(boolean value, String message) {
        checks++;
        if (!value) throw new AssertionError(message);
    }

    public static void main(String[] args) {
        Build.VERSION.SDK_INT = 31;
        Process.uid = 2000;
        AudioRecord.uninitializedSource = 3;
        int before = AudioRecord.builderCalls;
        AudioRecord r = PhoneAudioBridge.createAudioRecord(640);
        check(r.getAudioSource() == 4, "builder fallback must use VOICE_CALL(4)");
        check(r.getState() == AudioRecord.STATE_INITIALIZED, "builder fallback initialized");
        check(AudioRecord.builderCalls == before + 2, "builder must be retried with fallback source");
        check(AudioRecord.lastContext != null, "fallback keeps shell attribution context");
        check(AudioRecord.requestedSource == 4, "builder requested fallback source");
        r.release();
        AudioRecord.uninitializedSource = -1;
        check(AudioRecord.live == 0, "no capture endpoint leak");
        System.out.println("PASS CaptureAttributionFallbackTests checks=" + checks);
    }
}
