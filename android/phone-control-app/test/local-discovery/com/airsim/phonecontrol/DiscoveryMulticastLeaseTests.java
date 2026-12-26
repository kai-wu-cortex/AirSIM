package com.airsim.phonecontrol;
import android.content.Context;
import android.os.SystemClock;
public final class DiscoveryMulticastLeaseTests {
    private static int checks;
    private static void check(boolean ok) { if(!ok)throw new AssertionError("check "+checks);checks++; }
    public static void main(String[] args) {
        Context context=new Context();SystemClock.now=0;
        var lease=new DiscoveryMulticastLease();
        lease.acquire(context);check(context.wifi.last.held);check(!context.wifi.last.referenceCounted);
        lease.acquire(context);check(context.wifi.creates==1);
        var first=context.wifi.last;lease.close();check(!first.held);check(first.releases==1);
        lease.close();check(first.releases==1);
        lease.acquire(context);check(context.wifi.creates==2);check(context.wifi.last.held);
        lease.close();context.wifi.deny=true;
        lease.acquire(context);int count=context.wifi.creates;check(!context.wifi.last.held);
        lease.acquire(context);check(context.wifi.creates==count);
        SystemClock.now=30001;context.wifi.deny=false;
        lease.acquire(context);check(context.wifi.creates==count+1);check(context.wifi.last.held);
        lease.close();check(!context.wifi.last.held);
        System.out.println("DiscoveryMulticastLeaseTests: "+checks+" checks passed");
    }
}
