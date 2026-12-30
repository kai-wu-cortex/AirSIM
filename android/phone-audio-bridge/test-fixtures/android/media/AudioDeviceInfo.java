package android.media;

public final class AudioDeviceInfo {
    private final boolean source;
    private final int type, id;
    public AudioDeviceInfo() { this(false); }
    public AudioDeviceInfo(boolean source) { this(source, 18, 7); }
    public AudioDeviceInfo(boolean source, int type, int id) { this.source = source; this.type = type; this.id = id; }
    public boolean isSink() { return !source; }
    public boolean isSource() { return source; }
    public int[] getSampleRates() { return source ? new int[]{8000,16000,48000} : new int[]{44100,48000}; }
    public int[] getChannelCounts() { return source ? new int[]{1,2} : new int[]{2}; }
    public int[] getEncodings() { return new int[]{2}; }
    public int getType() { return type; }
    public int getId() { return id; }
}
