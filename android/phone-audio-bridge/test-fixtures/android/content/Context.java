package android.content;
/** OS boundary; the shell context must supply its own identity without an application base. */
public abstract class Context {
    public abstract String getPackageName();
    public abstract String getOpPackageName();
    public abstract String getAttributionTag();
    public abstract AttributionSource getAttributionSource();
    public abstract int getDeviceId();
}
