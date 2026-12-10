package android.content;
/** Carries identity only; no Android Binder service runs in JVM tests. */
public final class AttributionSource {
    private final int uid;
    private final String pkg;
    private AttributionSource(int uid,String pkg){this.uid=uid;this.pkg=pkg;}
    public int getUid(){return uid;}
    public String getPackageName(){return pkg;}
    public static final class Builder {
        private final int uid;private String pkg;
        public Builder(int uid){this.uid=uid;}
        public Builder setPackageName(String value){pkg=value;return this;}
        public AttributionSource build(){return new AttributionSource(uid,pkg);}
    }
}
