package com.airsim.phonecontrol;
import android.content.Context;
public final class VoWLANPairingStore {
    public static final class Record {
        public String id() { return "test-pairing"; }
        public byte[] secretCopy() { return new byte[32]; }
    }
    public static volatile boolean paired = true;
    static final PairingAuthorizationCache cache = new PairingAuthorizationCache();
    static final java.util.concurrent.atomic.AtomicInteger validations = new java.util.concurrent.atomic.AtomicInteger();
    public static boolean isPaired(Context ignored, String id) { boolean allowed=paired;
        return cache.contains(allowed?"paired":"revoked",id,()->{
            validations.incrementAndGet();
            try{Thread.sleep(40);}catch(InterruptedException e){Thread.currentThread().interrupt();}
            return allowed?java.util.Set.of("test-pairing"):java.util.Set.of();
        }); }
    public static java.util.List<Record> records(Context ignored) { return paired ? java.util.List.of(new Record()) : java.util.List.of(); }
    public static byte[] load(Context ignored) { return new byte[32]; }
    public static Record match(Context ignored, String signature, String canonical,
                               long timestamp, long now) {
        return paired && VoWLANAuth.verify(new byte[32], signature, canonical, timestamp, now) ? new Record() : null;
    }
}
