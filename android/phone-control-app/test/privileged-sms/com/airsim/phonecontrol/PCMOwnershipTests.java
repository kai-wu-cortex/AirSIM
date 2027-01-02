package com.airsim.phonecontrol;

import android.content.Context;
import android.os.IBinder;
import java.io.*;
import java.lang.reflect.*;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

public final class PCMOwnershipTests {
    private static int checks;
    public static void main(String[] args) throws Exception {
        ShizukuBridgeUserService first = configured();
        ShizukuBridgeUserService second = configured();
        int[] recoveryReads = {0};
        set(second, "isolationStore", new LocalAudioIsolationController.Store() {
            public LocalAudioIsolationController.Snapshot read() { recoveryReads[0]++; return null; }
            public void save(LocalAudioIsolationController.Snapshot value) { }
            public void clear() { }
        });
        String firstFailure = startFailure(first);
        check(!firstFailure.contains("ownership already held"), "first owner could not reserve bridge");
        check(startFailure(second).contains("ownership already held"), "second supervisor entered PCM cleanup/start");
        check(recoveryReads[0] == 0, "second supervisor must not recover a live owner's isolation journal");
        Child child = new Child();
        set(first, "bridgeProcess", child);
        first.shutdown();
        first.shutdown();
        check(child.stops == 1 && !child.alive, "shutdown did not stop its child exactly once");
        check(startFailure(first).contains("service is stopping"), "late restart resurrected stopped supervisor");
        check(!startFailure(second).contains("ownership already held"), "handover did not release bridge lease");
        check(recoveryReads[0] == 1, "journal recovery is allowed only after exclusive ownership handover");
        Method monitor = ShizukuBridgeUserService.class.getDeclaredMethod("monitorBridge", java.lang.Process.class);
        monitor.setAccessible(true);
        monitor.invoke(first, child);
        check(startFailure(first).contains("service is stopping"), "late process-exit monitor re-enabled bridge");
        second.shutdown();
        ShizukuBridgeUserService late = configured();
        startFailure(late);
        java.util.concurrent.atomic.AtomicReference<Throwable> failure = new java.util.concurrent.atomic.AtomicReference<>();
        Thread pendingRestart = new Thread(() -> {
            try { monitor.invoke(late, new Child()); }
            catch (Throwable error) { failure.set(error); }
        });
        pendingRestart.start();
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2);
        while (pendingRestart.getState() != Thread.State.TIMED_WAITING && System.nanoTime() < deadline) Thread.sleep(5);
        check(pendingRestart.getState() == Thread.State.TIMED_WAITING, "did not reach queued restart delay");
        late.shutdown();
        pendingRestart.join(2500);
        check(!pendingRestart.isAlive() && failure.get() == null, "queued restart failed to finish: " + failure.get());
        Field desired = ShizukuBridgeUserService.class.getDeclaredField("bridgeDesired");
        desired.setAccessible(true);
        check(!desired.getBoolean(late), "restart captured before shutdown re-enabled the stopped supervisor");
        serverDeathAndHandover();
        serverReconnect();
        System.out.println("PCM ownership tests passed: " + checks + " assertions (no phone processes or audio)");
    }
    private static void serverDeathAndHandover() throws Exception {
        var owner = configured();
        var replacement = configured();
        var server = new Server();
        var next = new Server();
        var exit = new CountDownLatch(1);
        set(owner, "exitProcess", (Runnable) exit::countDown);
        set(owner, "serviceContext", new Context("airsim.test.ownership"));
        Context.audio.mode = 2;
        Server dead = new Server();
        dead.alive = false;
        check(startFailure(replacement, dead).contains("unavailable"), "already dead server took ownership");
        check(!startFailure(owner, server).contains("ownership already held"), "owner could not acquire lock");
        var child = new Child();
        set(owner, "bridgeProcess", child);
        check(startWithServer(owner, server).contains("service_revision=" + PrivilegedBridgeProtocol.SERVICE_REVISION),
                "wrong service revision");
        check(server.links == 1, "repeated start registered duplicate server callbacks");
        check(startFailure(owner, next).contains("still active"), "healthy server replaced by another server");
        server.die();
        check(startFailure(replacement, next).contains("ownership already held"), "took over during a call");
        check(child.alive && exit.getCount() == 1, "lost call on Shizuku restart");
        synchronized (owner) {
            Field field = ShizukuBridgeUserService.class.getDeclaredField("pcmEvidence");
            field.setAccessible(true);
            PCMHealthEvidence evidence = (PCMHealthEvidence) field.get(owner);
            evidence.observe("{\"event\":\"client_ready\"}");
            evidence.observe("{\"event\":\"uplink_error\"}");
            Context.audio.mode = 0;
        }
        check(!exit.await(950, TimeUnit.MILLISECONDS), "active PCM session interrupted after carrier returned idle");
        synchronized (owner) {
            Field field = ShizukuBridgeUserService.class.getDeclaredField("pcmEvidence");
            field.setAccessible(true);
            ((PCMHealthEvidence) field.get(owner)).observe("{\"event\":\"client_closed\"}");
        }
        check(!startFailure(replacement, next).contains("ownership already held"), "idle owner never handed over");
        check(exit.await(1, TimeUnit.SECONDS) && child.stops == 1, "owner shutdown incomplete");
        replacement.shutdown();
    }
    private static void serverReconnect() throws Exception {
        var owner = configured();
        var old = new Server();
        var current = new Server();
        var exit = new CountDownLatch(1);
        set(owner, "exitProcess", (Runnable) exit::countDown);
        set(owner, "serviceContext", new Context("airsim.test.ownership"));
        startFailure(owner, old);
        var child = new Child();
        set(owner, "bridgeProcess", child);
        Context.audio.mode = 0;
        Context.serviceMissing = true;
        old.die();
        check(!exit.await(950, TimeUnit.MILLISECONDS), "unknown carrier state treated as idle");
        synchronized (owner) {
            Context.serviceMissing = false;
            check(startWithServer(owner, current).contains("pcm=running"), "fresh server could not adopt live child");
        }
        check(!exit.await(950, TimeUnit.MILLISECONDS) && child.alive, "delayed death retired a reconnected service");
        owner.shutdown();
    }
    private static String startWithServer(ShizukuBridgeUserService service, Server server) throws Exception {
        Method start = ShizukuBridgeUserService.class.getDeclaredMethod("startWithServer", IBinder.class);
        start.setAccessible(true);
        return (String) start.invoke(service, server);
    }
    private static String startFailure(ShizukuBridgeUserService service, Server server) throws Exception {
        try { startWithServer(service, server); throw new AssertionError("expected unavailable PCM"); }
        catch (InvocationTargetException error) {
            if (!(error.getCause() instanceof IOException)) throw error;
            return error.getCause().getMessage();
        }
    }
    private static final class Server implements IBinder {
        volatile boolean alive = true;
        int links;
        DeathRecipient recipient;
        public boolean isBinderAlive() { return alive; }
        public void linkToDeath(DeathRecipient value, int flags) { links++; recipient = value; }
        void die() { alive = false; recipient.binderDied(); }
    }
    private static ShizukuBridgeUserService configured() throws Exception {
        var service = new ShizukuBridgeUserService();
        set(service, "sourceApk", "/test/airsim.apk");
        set(service, "packageName", "airsim.test.ownership");
        set(service, "standalonePCM", true);
        return service;
    }
    private static String startFailure(ShizukuBridgeUserService service) throws Exception {
        Method start = ShizukuBridgeUserService.class.getDeclaredMethod("ensureBridgeStarted");
        start.setAccessible(true);
        try { start.invoke(service); throw new AssertionError("test must not launch a real Android process"); }
        catch (InvocationTargetException error) {
            if (!(error.getCause() instanceof IOException)) throw error;
            return error.getCause().getMessage();
        }
    }
    private static void set(Object object, String name, Object value) throws Exception {
        Field field = object.getClass().getDeclaredField(name); field.setAccessible(true); field.set(object, value);
    }
    private static void check(boolean value, String message) { checks++; if (!value) throw new AssertionError(message); }
    private static final class Child extends java.lang.Process {
        boolean alive = true; int stops;
        public OutputStream getOutputStream() { return new ByteArrayOutputStream(); }
        public InputStream getInputStream() { return new ByteArrayInputStream(new byte[0]); }
        public InputStream getErrorStream() { return getInputStream(); }
        public int waitFor() { return 0; }
        public boolean waitFor(long timeout, TimeUnit unit) { return !alive; }
        public int exitValue() { return 0; }
        public boolean isAlive() { return alive; }
        public void destroy() { stops++; alive = false; }
    }
}
