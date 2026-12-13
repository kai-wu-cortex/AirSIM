package android.content;
public class ContextWrapper extends Context {
    private final Context base;
    public ContextWrapper(Context base) { this.base=base; }
    public String getPackageName(){return base.getPackageName();}
    public String getOpPackageName(){return base.getOpPackageName();}
    public String getAttributionTag(){return base.getAttributionTag();}
    public AttributionSource getAttributionSource(){return base.getAttributionSource();}
    public int getDeviceId(){return base.getDeviceId();}
}
