package android.media;

/** External OS boundary: allocating capture succeeds, later Android setup is unavailable. */
public class AudioRecord {
    public static int live, released;
    public static boolean rejectPreferred, reject8k;
    public static AudioDeviceInfo preferred;
    public static int requestedSource, requestedRate, requestedBuffer;
    private volatile int state = 1;
    private int mRecordSource;
    public static boolean auditFailure, unrelatedFailure, retryFailure, android17Frames;
    public static int starts, sourceAtStart;
    // When >= 0, the given source constructs in STATE_UNINITIALIZED (getState()==0),
    // simulating ROMs where VOICE_DOWNLINK cannot be opened (e.g. HUAWEI C5 LTE).
    public static int uninitializedSource = -1;
    public int getAudioSource() { return mRecordSource; }
    public static final int STATE_INITIALIZED = 1;
    public static final int RECORDSTATE_RECORDING = 3;
    public AudioRecord(int source, int rate, int channels, int encoding, int bytes) { live++; mRecordSource = source; requestedSource = source; requestedRate = rate; requestedBuffer = bytes; }
    public boolean setPreferredDevice(AudioDeviceInfo device) { preferred = device; return !rejectPreferred; }
    public static int getMinBufferSize(int rate, int channels, int encoding) { return reject8k && rate == 8000 ? -2 : 320; }
    public int getState() { return mRecordSource == uninitializedSource ? 0 : 1; }
    public int getAudioSessionId() { return 100; }
    public int getRecordingState() { return state; }
    public AudioDeviceInfo getRoutedDevice() { return preferred; }
    public AudioRecordingConfiguration getActiveRecordingConfiguration() { return null; }
    public int read(byte[] data,int offset,int size,int mode) {
        try { Thread.sleep(5); } catch(InterruptedException ignored) { return -3; }
        if(state!=3) return -3;
        for(int i=offset;i<offset+size;i+=2) { data[i]=64; data[i+1]=0; }
        return size;
    }
    public void startRecording() {
        starts++; sourceAtStart = mRecordSource;
        if (unrelatedFailure) throw new NullPointerException("unrelated");
        if (auditFailure && mRecordSource != 5) {
            NullPointerException error = new NullPointerException("private OEM message");
            StackTraceElement require = new StackTraceElement("java.util.Objects", "requireNonNull", "Objects.java", 1);
            StackTraceElement start = new StackTraceElement("android.media.AudioRecord", "startRecording", "AudioRecord.java", 1560);
            error.setStackTrace(android17Frames
                    ? new StackTraceElement[]{new StackTraceElement("java.util.Objects", "throwNullPointerException", "Objects.java", 504), require, start}
                    : new StackTraceElement[]{require, start});
            throw error;
        }
        if (retryFailure) throw new SecurityException("denied");
        state = 3;
    }
    public void stop() { state = 1; }
    public void release() { released++; live--; }
}
