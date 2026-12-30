package android.telecom;

public class InCallService extends android.content.Context {
    public int launches;
    public void startActivity(android.content.Intent intent) { launches++; }
    public void onCallAdded(Call call) {}
    public void onCallRemoved(Call call) {}
    public void onCallAudioStateChanged(CallAudioState state) {}
    public void onBringToForeground(boolean showDialpad) {}
    public CallAudioState getCallAudioState(){return null;}
    public void setMuted(boolean muted) {}
    public void setAudioRoute(int route) {}
    public void onDestroy() {}
}
