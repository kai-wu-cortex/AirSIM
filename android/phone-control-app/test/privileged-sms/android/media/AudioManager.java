package android.media;
public class AudioManager {
    public static final int STREAM_VOICE_CALL = 0, ADJUST_MUTE = -100, ADJUST_UNMUTE = 100;
    public String vendorRx = "";
    public final java.util.List<String> vendorWrites = new java.util.ArrayList<>();
    public String getParameters(String key) { return vendorRx; }
    public void setParameters(String command) {
        vendorWrites.add(command);
        if (!vendorRx.isEmpty()) vendorRx = command;
    }
    public int volume = 5, writes;
    public boolean muted, rejectWrites, microphone;
    public int mode = 2;
    public boolean isStreamMute(int stream) { return muted; }
    public int getStreamVolume(int stream) { return volume; }
    public int getLastAudibleStreamVolume(int stream) { return volume; }
    public int getStreamMinVolume(int stream) { return 0; }
    public void setStreamVolume(int stream, int value, int flags) {
        if (rejectWrites) throw new IllegalStateException("fixture rejected write");
        volume = value; writes++;
    }
    public void adjustStreamVolume(int stream, int direction, int flags) {
        muted = direction == ADJUST_MUTE; writes++;
    }
    public int getMode() { return mode; }
    public boolean isMicrophoneMute() { return microphone; }
    public void setMicrophoneMute(boolean value) { microphone = value; }
    public boolean isSpeakerphoneOn() { return false; }
}
