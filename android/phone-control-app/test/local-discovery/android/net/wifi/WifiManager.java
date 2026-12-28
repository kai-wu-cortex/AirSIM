package android.net.wifi;
public final class WifiManager {
    public int creates;
    public boolean deny;
    public MulticastLock last;
    public MulticastLock createMulticastLock(String tag) {
        creates++;last=new MulticastLock(this);return last;
    }
    public static final class MulticastLock {
        private final WifiManager owner;
        public boolean held, referenceCounted=true;
        public int releases;
        MulticastLock(WifiManager owner) { this.owner=owner; }
        public void setReferenceCounted(boolean value) { referenceCounted=value; }
        public void acquire() { if(owner.deny)throw new SecurityException("simulated");held=true; }
        public boolean isHeld() { return held; }
        public void release() { releases++;held=false; }
    }
}
