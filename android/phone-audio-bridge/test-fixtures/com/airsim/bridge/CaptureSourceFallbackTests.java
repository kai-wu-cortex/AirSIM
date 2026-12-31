package com.airsim.bridge;

import android.media.AudioRecord;
import android.os.Build;

/** VOICE_DOWNLINK -> VOICE_CALL capture-source fallback (HUAWEI C5 LTE class). */
public final class CaptureSourceFallbackTests {
    private static int checks;
    private static void check(boolean value, String message) {
        checks++;
        if (!value) throw new AssertionError(message);
    }
    private static void reset() {
        AudioRecord.uninitializedSource = -1;
        AudioRecord.auditFailure = AudioRecord.unrelatedFailure = AudioRecord.retryFailure = false;
        AudioRecord.live = 0;
        AudioRecord.released = 0;
        AudioRecord.requestedSource = -1;
        Build.MANUFACTURER = "HUAWEI";
        Build.VERSION.SDK_INT = 31;
    }

    public static void main(String[] args) {
        // Healthy device: VOICE_DOWNLINK initializes, no fallback, single recorder.
        reset();
        AudioRecord r = PhoneAudioBridge.createAudioRecord(320);
        check(r.getAudioSource() == 3, "healthy device keeps VOICE_DOWNLINK(3)");
        check(r.getState() == AudioRecord.STATE_INITIALIZED, "recorder initialized");
        check(AudioRecord.released == 0, "no throwaway recorder on healthy device");
        r.release();

        // HUAWEI C5 LTE: VOICE_DOWNLINK(3) is uninitialized; must fall back to VOICE_CALL(4).
        reset();
        AudioRecord.uninitializedSource = 3;
        r = PhoneAudioBridge.createAudioRecord(320);
        check(r.getAudioSource() == 4, "fallback recorder must use VOICE_CALL(4)");
        check(r.getState() == AudioRecord.STATE_INITIALIZED, "fallback recorder initialized");
        check(AudioRecord.released == 1, "failed VOICE_DOWNLINK recorder must be released");
        check(AudioRecord.requestedSource == 4, "native construction uses fallback source");
        r.release();

        // Even with HONOR audit failure active, fallback still returns an initialized recorder
        // (the audit bypass is applied later at startRecording time).
        reset();
        AudioRecord.uninitializedSource = 3;
        AudioRecord.auditFailure = true;
        r = PhoneAudioBridge.createAudioRecord(320);
        check(r.getAudioSource() == 4, "fallback works alongside HONOR audit mode");
        r.release();
        AudioRecord.auditFailure = false;
        AudioRecord.uninitializedSource = -1;

        check(AudioRecord.live == 0, "test endpoints released");
        System.out.println("CaptureSourceFallbackTests: " + checks + " checks passed");
    }
}
