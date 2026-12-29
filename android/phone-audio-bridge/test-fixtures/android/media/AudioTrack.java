package android.media;

/** Only the platform buffer query is available; actual playback setup fails at the OS boundary. */
public class AudioTrack {
    public static android.content.Context lastContext;
    public static int contextCalls;
    public static SecurityException denied;
    public static int live, released;
    public static volatile byte[] received;
    public static boolean stallWrites;
    public static boolean rejectSink, wrongRoute;
    public static boolean hiddenRoute;
    public static int bindings;
    public AudioDeviceInfo getRoutedDevice() { return hiddenRoute ? null : new AudioDeviceInfo(wrongRoute); }
    public int write(byte[] frame, int offset, int count, int mode) {
        if (stallWrites) return 0;
        received = java.util.Arrays.copyOfRange(frame, offset, offset+count);
        return count;
    }
    public static boolean reject8kMono, rejectNativeBuild;
    private int state = 1;
    public static int getMinBufferSize(int rate, int channels, int encoding) { return reject8kMono && rate == 8000 ? -2 : 320; }
    public boolean setPreferredDevice(AudioDeviceInfo device) {
        bindings++;
        return !rejectSink && device != null && device.isSink();
    }
    public int getState() { return 1; }
    public int getPlayState() { return state; }
    public void play() { state = 3; }
    public void stop() { state = 1; }
    public void release() { live--; released++; }
    public static final class Builder {
        private android.content.Context context;
        public Builder setContext(android.content.Context value) {
            if (android.os.Build.VERSION.SDK_INT < 34) throw new NoSuchMethodError("AudioTrack.Builder.setContext");
            contextCalls++;
            context = value;
            return this;
        }
        public Builder setAudioAttributes(AudioAttributes attributes) { return this; }
        public Builder setAudioFormat(AudioFormat format) { return this; }
        public Builder setBufferSizeInBytes(int bytes) { return this; }
        public Builder setTransferMode(int mode) { return this; }
        public AudioTrack build() {
            lastContext = context;
            if (denied != null) throw denied;
            if (rejectNativeBuild && AudioFormat.rate == 48000) throw new UnsupportedOperationException();
            live++; return new AudioTrack(); }
    }
}
