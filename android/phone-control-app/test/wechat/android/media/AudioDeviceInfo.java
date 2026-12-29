package android.media;
public record AudioDeviceInfo(int type) {
    public static final int TYPE_REMOTE_SUBMIX = 25;
    public int getType() { return type; }
}
