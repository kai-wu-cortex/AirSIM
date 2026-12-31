package android.media;

/** OS boundary variant: Android 12 AppOps rejects headless capture without an owned package. */
public class AudioRecord {
    public static int live, released;
    public static boolean rejectPreferred, reject8k;
    public static AudioDeviceInfo preferred;
    public static int requestedSource, requestedRate, requestedBuffer;
    private volatile int state = 1;
    private int mRecordSource;
    public static boolean auditFailure, unrelatedFailure, retryFailure;
    public static int starts, sourceAtStart;
    // When >= 0, the given source constructs in STATE_UNINITIALIZED (getState()==0),
    // simulating ROMs where VOICE_DOWNLINK cannot be opened (e.g. HUAWEI C5 LTE).
    public static int uninitializedSource = -1;
    public int getAudioSource() { return mRecordSource; }
    public static final int STATE_INITIALIZED = 1;
    public static final int RECORDSTATE_RECORDING = 3;
    public static android.content.Context lastContext;
    public static int requestedChannels,requestedEncoding,builderCalls;
    public static RuntimeException builderFailure;
    public AudioRecord(int source,int rate,int channels,int encoding,int bytes){this(source,rate,channels,encoding,bytes,null);}
    private AudioRecord(int source,int rate,int channels,int encoding,int bytes,android.content.Context context){
        if(context==null&&android.os.Build.VERSION.SDK_INT>=31&&android.os.Process.myUid()==2000)
            throw new SecurityException("Specified package uid:2000 under uid 2000");
        if(context!=null){
            var attribution=context.getAttributionSource();
            String pkg=attribution.getPackageName();
            if(attribution.getUid()!=android.os.Process.myUid()||!("root".equals(pkg)||"com.android.shell".equals(pkg))
                    ||!pkg.equals(context.getPackageName())||!pkg.equals(context.getOpPackageName()))
                throw new SecurityException("AppOps package/UID mismatch");
            if(android.os.Build.VERSION.SDK_INT>=34&&context.getDeviceId()!=0)
                throw new IllegalStateException("shell capture selected a virtual device");
        }
        live++;mRecordSource=source;requestedSource=source;requestedRate=rate;requestedBuffer=bytes;
        requestedChannels=channels;requestedEncoding=encoding;lastContext=context;
    }
    public static final class Builder {
        private android.content.Context context;
        private int source,bytes;
        public Builder setContext(android.content.Context value){context=value;return this;}
        public Builder setAudioSource(int value){source=value;return this;}
        public Builder setAudioFormat(AudioFormat value){return this;}
        public Builder setBufferSizeInBytes(int value){bytes=value;return this;}
        public AudioRecord build(){
            builderCalls++;
            if(builderFailure!=null)throw builderFailure;
            return new AudioRecord(source,AudioFormat.rate,AudioFormat.channels,AudioFormat.encoding,bytes,context);
        }
    }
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
            error.setStackTrace(new StackTraceElement[]{
                new StackTraceElement("java.util.Objects", "requireNonNull", "Objects.java", 1),
                new StackTraceElement("android.media.AudioRecord", "startRecording", "AudioRecord.java", 1560)});
            throw error;
        }
        if (retryFailure) throw new SecurityException("denied");
        state = 3;
    }
    public void stop() { state = 1; }
    public void release() { released++; live--; }
}
