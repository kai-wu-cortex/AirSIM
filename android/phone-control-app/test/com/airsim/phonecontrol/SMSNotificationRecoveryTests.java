package com.airsim.phonecontrol;
import java.util.ArrayDeque;
import java.util.ArrayList;

public final class SMSNotificationRecoveryTests {
    public static void main(String[] args) {
        var recovery = new SMSNotificationRecovery();
        var tasks = new ArrayDeque<Runnable>();
        var delays = new ArrayList<Long>();
        int[] scans = {0};
        SMSNotificationRecovery.Scheduler scheduler = (task, delay) -> { tasks.add(task); delays.add(delay); };
        Runnable scan = () -> scans[0]++;
        recovery.request(scan, scheduler);
        for (int i=0;i<100;i++) recovery.request(scan, scheduler);
        check(tasks.size()==1, "notification burst coalesced");
        tasks.remove().run();
        check(scans[0]==1 && tasks.size()==1, "first scan schedules delayed retry");
        recovery.request(scan,scheduler);
        tasks.remove().run(); tasks.remove().run();
        check(scans[0]==3 && tasks.isEmpty(), "exactly three attempts");
        check(delays.equals(java.util.List.of(0L,2000L,8000L)), "bounded write-delay recovery");
        recovery.request(scan,scheduler);
        while (!tasks.isEmpty()) tasks.remove().run();
        check(scans[0]==6, "later notification can retry");
        recovery.request(() -> { throw new IllegalStateException(); },scheduler);
        int failures=0;
        while (!tasks.isEmpty()) { try { tasks.remove().run(); } catch (IllegalStateException e) { failures++; } }
        check(failures==3, "failed scan remains bounded and releases gate");
        recovery.request(scan,scheduler);
        check(tasks.size()==1, "failure does not disable future recovery");
        while (!tasks.isEmpty()) tasks.remove().run();
        try { recovery.request(scan,(task,delay)->{throw new IllegalStateException();}); } catch (IllegalStateException expected) { }
        recovery.request(scan,scheduler);
        check(tasks.size()==1, "scheduler failure releases gate");
        System.out.println("SMSNotificationRecoveryTests passed: 8 checks");
    }
    private static void check(boolean ok,String reason) { if (!ok) throw new AssertionError(reason); }
}
