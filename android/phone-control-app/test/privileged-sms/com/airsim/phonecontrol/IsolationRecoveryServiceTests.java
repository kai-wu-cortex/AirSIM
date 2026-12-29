package com.airsim.phonecontrol;

import java.lang.reflect.InvocationTargetException;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicLong;

/** Real service lifecycle and bounded OEM executor; no phones, calls, or audio. */
public final class IsolationRecoveryServiceTests {
    private static final String ECHO = "minimum_with_mic_mute";
    private static int checks;
    public static void main(String[] args) throws Exception {
        vendorPolicyLifecycle();
        shutdownRetriesAfterTransientFailure();
        lateWriteIsRestoredBeforeExit("isolate_local");
        lateWriteIsRestoredBeforeExit(ECHO);
        ownerLeaseAndLateHeartbeat();
        restartUsesOriginalSnapshot();
        coordinatorOnlyRenewsOwnedExperiment();
        echoPolicyReadsBackMicAndVolume();
        echoPolicyFailureAndRestore();
        echoPolicyNeedsAnOwner();
        echoPolicySurvivesProcessLoss();
        echoPolicySwitchesRestoreBeforeReapplying();
        System.out.println("IsolationRecoveryServiceTests passed: " + checks + " checks");
    }

    private static void vendorPolicyLifecycle() throws Exception {
        var f = new Fixture();
        set(f.service, "standalonePCM", true);
        android.os.Build.HARDWARE = "qcom";
        var evidence = (PCMHealthEvidence) field(f.service, "pcmEvidence");
        try {
            try { f.apply(true, "vowlan", "vendor_rx"); throw new AssertionError("no PCM owner"); }
            catch (java.io.IOException expected) {}
            evidence.observe("{\"event\":\"client_ready\",\"result\":\"receive_only_capture\"}");
            try { f.apply(true, "vowlan", "vendor_rx"); throw new AssertionError("early media admitted"); }
            catch (java.io.IOException expected) {}
            check(f.audio.vendorWrites.isEmpty(), "write before duplex");
            evidence.observe("{\"event\":\"client_ready\",\"result\":\"audio_initialized\"}");
            f.apply(true, "voble", "vendor_rx");
            check(f.audio.vendorWrites.equals(java.util.List.of("device_mute=true;direction=rx"))
                    && f.audio.volume == 5 && !f.audio.muted && !f.audio.microphone, "only Samsung Qualcomm RX");
            var snapshot = f.snapshot();
            check(snapshot.targetSatisfied() && snapshot.diagnostic().contains("vendor_result=requested")
                    && !snapshot.diagnostic().contains("vendor_result=readback"), "no acoustic overclaim");
            f.now.addAndGet(IsolationLease.DURATION_MILLIS + 1);
            f.tick();
            check(f.audio.vendorWrites.size() == 2 && f.audio.vendorWrites.get(1).equals("device_mute=false;direction=rx")
                    && f.store.read() == null, "owner lease expiry");
            f.apply(true, "cloud", "vendor_rx");
            f.apply(true, "cloud", "preserve_volume");
            check(f.audio.vendorWrites.size() == 4 && f.store.read() == null, "switch to preserve restores vendor key");
            android.os.Build.HARDWARE = "mt6768";
            f.audio.vendorRx = "Set_SpeechCall_DL_Mute=0";
            f.apply(true, "vowlan", "vendor_rx");
            check(f.snapshot().targetSatisfied() && f.snapshot().diagnostic().contains("vendor_result=readback"), "MTK readback");
            f.audio.vendorRx = "Set_SpeechCall_DL_Mute=0"; // ROM resets the parameter when the route changes.
            check(!f.snapshot().targetSatisfied(), "do not cache a stale positive readback");
            f.apply(true, "vowlan", "vendor_rx");
            check(f.snapshot().targetSatisfied(), "reassert only on readback drift");
            evidence.observe("{\"event\":\"adaptive_path\",\"hint\":2,\"result\":\"selected\"}");
            evidence.observe("{\"event\":\"voice_tx_recovery\",\"result\":\"exhausted\"}");
            f.tick();
            check(f.store.read() != null, "switching uplink must retain the current Rx lease");
            evidence.observe("{\"event\":\"adaptive_path\",\"hint\":2,\"result\":\"exhausted\"}");
            f.tick();
            check(f.store.read() == null && f.audio.vendorRx.endsWith("=0"), "final Tx failure releases vendor mute");
            evidence.observe("{\"event\":\"audio_initialized\"}");
            evidence.observe("{\"event\":\"client_ready\",\"result\":\"audio_initialized\"}");
            f.apply(true, "vowlan", "vendor_rx");
            check(f.store.read() != null, "new duplex session can reapply mute");
            evidence.observe("{\"event\":\"client_closed\"}");
            f.tick();
            check(f.store.read() == null && f.audio.vendorRx.endsWith("=0"), "client closed releases before lease deadline");
            android.os.Build.HARDWARE = "test";
            evidence.observe("{\"event\":\"client_ready\",\"result\":\"audio_initialized\"}");
            int writes = f.audio.vendorWrites.size();
            check(f.apply(true, "vowlan", "vendor_rx").contains("output_fallback=true")
                    && f.audio.volume == 1 && f.audio.vendorWrites.size() == writes && !f.audio.muted,
                    "unknown hardware conservatively falls back");
            f.apply(false, "vowlan", "vendor_rx");
            check(f.audio.volume == 5, "fallback restores user volume");
        } finally { android.os.Build.HARDWARE = "test"; f.service.shutdown(); }
    }

    private static void echoPolicyReadsBackMicAndVolume() throws Exception {
        Fixture f = new Fixture();
        String applied = f.apply(true, "vowlan", ECHO);
        check(applied.contains("mic_muted=true") && f.audio.microphone && f.audio.volume == 1
                && !f.audio.muted && f.store.read() != null, "verified mic and audible capture with recovery");
        var first = f.snapshot();
        check(first.requiresMic() && first.microphoneMuted() && first.targetSatisfied()
                && !first.isolatesLocal() && first.minimumVolumePolicy(), "wrong echo snapshot");
        check(android.media.AudioSystem.earpiece == 7 && android.media.AudioSystem.speaker == 9,
                "echo mode must not use the native zero-volume route");
        f.audio.microphone = false;
        check(!f.snapshot().targetSatisfied() && f.snapshot().diagnostic().contains("mic_muted=false"),
                "ignored microphone drift");
        f.apply(true, "voble", ECHO);
        f.audio.volume = 4;
        check(f.audio.microphone && !f.snapshot().targetSatisfied(), "volume drift or mic repair");
        f.apply(true, "cloud", ECHO);
        check(f.snapshot().targetSatisfied(), "route change did not reassert minimum and mic");
        f.apply(true, "cloud", "preserve_volume");
        check(!f.audio.microphone && f.audio.volume == 5 && f.store.read() == null,
                "policy switch lost original mic or volume");
        f.audio.microphone = true;
        f.audio.muted = true;
        f.apply(true, "voble", ECHO);
        check(!f.audio.muted && f.audio.microphone, "voice stream mute and mic mute are independent");
        f.apply(false, "voble", ECHO);
        check(f.audio.microphone && f.audio.muted && f.audio.volume == 5, "pre-existing mute lost");
        f.service.shutdown();
    }

    private static void echoPolicyFailureAndRestore() throws Exception {
        Fixture f = new Fixture();
        f.audio.ignoreMute = true;
        try { f.apply(true, "vowlan", ECHO); throw new AssertionError("silent OEM refusal reported success"); }
        catch (java.io.IOException expected) { checks++; }
        check(!f.audio.microphone && f.audio.volume == 5 && f.store.read() == null,
                "failed activation must roll back all changes");
        f.audio.ignoreMute = false;
        f.audio.rejectWrites = true;
        try { f.apply(true, "vowlan", ECHO); throw new AssertionError("volume failure hidden"); }
        catch (IllegalStateException expected) { checks++; }
        check(!f.audio.microphone && f.store.read() == null, "volume failure left the mic muted");
        f.audio.rejectWrites = false;
        f.apply(true, "vowlan", ECHO);
        f.audio.ignoreUnmute = true;
        try { f.apply(false, "vowlan", ECHO); throw new AssertionError("silent unmute refusal accepted"); }
        catch (java.io.IOException expected) { checks++; }
        check(f.audio.volume == 5 && f.audio.microphone && f.store.read() != null, "retry snapshot lost");
        f.audio.ignoreUnmute = false;
        f.retryTick();
        check(!f.audio.microphone && f.store.read() == null, "failed hangup restore not retried");
        f.service.shutdown();
    }

    private static void echoPolicyNeedsAnOwner() throws Exception {
        Fixture f = new Fixture();
        f.audio.mode = 0;
        try { f.apply(true, "vowlan", ECHO); throw new AssertionError("idle mic muted"); }
        catch (java.io.IOException expected) { checks++; }
        check(!f.audio.microphone && f.audio.writes == 0, "idle call changed OS audio");
        f.audio.mode = 2;
        f.apply(true, "cloud", ECHO);
        f.now.addAndGet(IsolationLease.DURATION_MILLIS - 1);
        invoke(f.service, "renewIsolationLease");
        f.now.incrementAndGet();
        f.tick();
        check(f.audio.microphone && f.audio.volume == 1, "live owner lease was not renewed");
        f.now.addAndGet(IsolationLease.DURATION_MILLIS);
        f.snapshot();
        invoke(f.service, "renewIsolationLease");
        f.tick();
        check(!f.audio.microphone && f.audio.volume == 5 && f.store.read() == null,
                "late read or renewal retained an orphaned mic mute");
        f.service.shutdown();
    }

    private static void echoPolicySurvivesProcessLoss() throws Exception {
        var store = new LocalAudioIsolationController.MemoryStore();
        Fixture before = new Fixture(store);
        before.audio.volume = 8;
        before.apply(true, "vowlan", ECHO);
        before.loseProcess();
        Fixture after = new Fixture(store, before.audio);
        invoke(after.service, "recoverInterruptedIsolation");
        check(!after.audio.microphone && after.audio.volume == 8 && store.read() == null,
                "restart did not restore original volume and microphone");
        after.apply(true, "vowlan", ECHO);
        after.service.shutdown();
        check(after.done().getCount() == 0 && after.audio.volume == 8 && !after.audio.microphone,
                "shutdown left echo suppression active");
    }

    private static void echoPolicySwitchesRestoreBeforeReapplying() throws Exception {
        Fixture f = new Fixture();
        f.apply(true, "vowlan", ECHO);
        f.apply(true, "vowlan", "isolate_local");
        check(f.audio.volume == 5 && f.audio.microphone && !f.store.read().minimumWithMic()
                && android.media.AudioSystem.earpiece == 0 && android.media.AudioSystem.speaker == 0,
                "switching to physical isolation must release the minimum-volume policy");
        f.apply(true, "vowlan", ECHO);
        check(f.audio.volume == 1 && f.audio.microphone && f.store.read().minimumWithMic()
                && android.media.AudioSystem.earpiece == 7 && android.media.AudioSystem.speaker == 9,
                "switching back must release the physical sinks first");
        f.apply(false, "vowlan", ECHO);
        check(!f.audio.microphone && f.audio.volume == 5 && f.store.read() == null,
                "the second policy must not keep the first policy's microphone mute");
        f.service.shutdown();
    }

    private static void shutdownRetriesAfterTransientFailure() throws Exception {
        Fixture f = new Fixture();
        f.apply(true); f.audio.rejectUnmute = true;
        f.service.shutdown();
        check(f.audio.microphone && f.store.read() != null, "failed shutdown retains state and journal");
        check(f.done().getCount() == 1, "failed restoration cannot authorize process exit");
        int attempts = f.audio.unmuteAttempts;
        f.tick();
        check(f.audio.unmuteAttempts == attempts, "restoration backs off instead of hammering OEM service");
        try { f.apply(true); throw new AssertionError("re-isolation during shutdown accepted"); }
        catch (java.io.IOException expected) { checks++; }
        f.audio.rejectUnmute = false;
        f.retryTick();
        check(!f.audio.microphone && f.store.read() == null, "cleanup retries after transient fault clears");
        check(f.done().getCount() == 0, "executor closes only after successful restoration");
        f.service.shutdown(); // Idempotent after verified cleanup.
    }

    private static void lateWriteIsRestoredBeforeExit(String policy) throws Exception {
        Fixture f = new Fixture();
        f.audio.blockMute = true;
        try { f.apply(true, "vowlan", policy); throw new AssertionError("blocked OEM write should time out"); }
        catch (TimeoutException expected) { checks++; }
        f.service.shutdown();
        check(f.done().getCount() == 1, "do not close the worker with an in-flight mute");
        f.audio.release.countDown();
        check(f.audio.muteFinished.await(2, TimeUnit.SECONDS), "late OEM write finished");
        long limit = System.nanoTime() + TimeUnit.SECONDS.toNanos(3);
        while (f.done().getCount() != 0 && System.nanoTime() < limit) { f.retryTick(); Thread.sleep(10); }
        check(f.done().getCount() == 0 && !f.audio.microphone && f.audio.volume == 5 && f.store.read() == null,
                policy + " late mute is undone before cleanup is considered complete");
    }

    private static void ownerLeaseAndLateHeartbeat() throws Exception {
        Fixture f = new Fixture(); f.apply(true);
        f.now.addAndGet(IsolationLease.DURATION_MILLIS - 1);
        invoke(f.service, "renewIsolationLease"); f.tick();
        check(f.audio.microphone, "current authenticated owner keeps isolation active");
        f.now.addAndGet(IsolationLease.DURATION_MILLIS);
        // Diagnostic queries cannot keep an orphaned daemon muted.
        invoke(f.service, "audioSnapshot");
        invoke(f.service, "renewIsolationLease"); // Too late; must not resurrect an expired lease.
        f.tick();
        check(!f.audio.microphone && f.store.read() == null, "App loss restores without App onDestroy");
        invoke(f.service, "renewIsolationLease"); f.tick();
        check(!f.audio.microphone, "late heartbeat cannot recreate an isolation session");
        f.service.shutdown();
    }

    private static void restartUsesOriginalSnapshot() throws Exception {
        var store = new LocalAudioIsolationController.MemoryStore();
        Fixture before = new Fixture(store); before.apply(true);
        // Simulate process loss, so shutdown/onDestroy cannot restore anything.
        before.loseProcess();
        Fixture after = new Fixture(store, before.audio);
        invoke(after.service, "recoverInterruptedIsolation");
        check(!after.audio.microphone && android.media.AudioSystem.earpiece == 7
                && android.media.AudioSystem.speaker == 9 && store.read() == null,
                "new service restores the saved originals before allowing bridge startup");
        after.service.shutdown();
    }

    private static void coordinatorOnlyRenewsOwnedExperiment() throws Exception {
        int[] renewals = {0};
        var coordinator = new PrivilegedBridgeCoordinator();
        coordinator.connect(new PrivilegedBridgeCoordinator.Transport() {
            public String startBridge() { return "pcm=running"; }
            public String status() { return "pcm=running"; }
            public String setLocalOutputMuted(boolean muted) { return "ok"; }
            public String setLocalOutputMuted(boolean muted, String route, String policy) { return "ok"; }
            public void renewIsolationLease() { renewals[0]++; }
            public String audioSnapshot() { return "muted=false volume=5 mode=2 speaker=false pcm=true output_policy=preserve_volume"; }
        });
        coordinator.setLocalOutputMuted(true); coordinator.audioSnapshot();
        check(renewals[0] == 0, "default calls never use the experimental IPC");
        coordinator.setOutputPolicy("isolate_local"); coordinator.audioSnapshot();
        check(renewals[0] == 1, "active experimental owner renews");
        coordinator.setLocalOutputMuted(false); coordinator.audioSnapshot();
        check(renewals[0] == 1, "hangup immediately stops client renewals");
        coordinator.setOutputPolicy(ECHO); coordinator.setLocalOutputMuted(true); coordinator.audioSnapshot();
        check(renewals[0] == 2, "new mic policy needs a live lease");
        coordinator.setOutputPolicy("minimum_nonzero_volume"); coordinator.audioSnapshot();
        check(renewals[0] == 2, "ordinary minimum must not renew mic policy");
        coordinator.setOutputPolicy("vendor_rx"); coordinator.audioSnapshot();
        check(renewals[0] == 3, "vendor request needs lease renewal");
        coordinator.setLocalOutputMuted(false); coordinator.audioSnapshot();
        check(renewals[0] == 3, "inactive vendor request never renews");
    }

    private static final class Fixture {
        final ShizukuBridgeUserService service = new ShizukuBridgeUserService();
        final AtomicLong now = new AtomicLong(100);
        final LocalAudioIsolationController.MemoryStore store;
        final FlakyAudio audio;
        Fixture() throws Exception { this(new LocalAudioIsolationController.MemoryStore()); }
        Fixture(LocalAudioIsolationController.MemoryStore store) throws Exception { this(store, new FlakyAudio()); }
        Fixture(LocalAudioIsolationController.MemoryStore store, FlakyAudio audio) throws Exception {
            this.store = store; this.audio = audio;
            android.os.Process.uid = 2000;
            android.content.Context.audio = audio;
            if (store.read() == null) { android.media.AudioSystem.earpiece = 7; android.media.AudioSystem.speaker = 9; }
            set(service, "serviceContext", new android.content.Context("fixture"));
            set(service, "bridgeOwnership", new android.net.LocalServerSocket("isolation-fixture"));
            set(service, "isolationStore", store);
            set(service, "isolationClock", (java.util.function.LongSupplier) now::get);
        }
        void apply(boolean active) throws Exception {
            apply(active, "vowlan", "isolate_local");
        }
        String apply(boolean active, String transport, String policy) throws Exception {
            var method = ShizukuBridgeUserService.class.getDeclaredMethod("setLocalOutputMuted", boolean.class, String.class, String.class);
            method.setAccessible(true);
            try { return (String) method.invoke(service, active, transport, policy); }
            catch (InvocationTargetException e) { throw (Exception) e.getCause(); }
        }
        AudioWatchdogSnapshot snapshot() throws Exception {
            return AudioWatchdogSnapshot.parse((String) invoke(service, "audioSnapshot"));
        }
        void loseProcess() throws Exception {
            ((BoundedAudioOperation) field(service, "audioOperations")).close();
            ((ScheduledExecutorService) field(service, "audioRecovery")).shutdownNow();
            ((android.net.LocalServerSocket) field(service, "bridgeOwnership")).close();
        }
        void tick() throws Exception { invoke(service, "recoverAudioTick"); }
        void retryTick() throws Exception { now.addAndGet(10_000); tick(); }
        CountDownLatch done() throws Exception { return (CountDownLatch) field(service, "shutdownComplete"); }
    }
    private static final class FlakyAudio extends android.media.AudioManager {
        volatile boolean rejectUnmute, blockMute, ignoreMute, ignoreUnmute;
        volatile int unmuteAttempts;
        final CountDownLatch release = new CountDownLatch(1), muteFinished = new CountDownLatch(1);
        @Override public void setMicrophoneMute(boolean value) {
            if (value ? ignoreMute : ignoreUnmute) return;
            if (!value) unmuteAttempts++;
            if (!value && rejectUnmute) throw new IllegalStateException("transient OEM unmute failure");
            if (value && blockMute) {
                for (;;) { try { release.await(); break; } catch (InterruptedException ignored) { } }
            }
            super.setMicrophoneMute(value);
            if (value) muteFinished.countDown();
        }
    }
    private static Object field(Object object, String name) throws Exception {
        var f = object.getClass().getDeclaredField(name); f.setAccessible(true); return f.get(object);
    }
    private static void set(Object object, String name, Object value) throws Exception {
        var f = object.getClass().getDeclaredField(name); f.setAccessible(true); f.set(object, value);
    }
    private static Object invoke(Object object, String name) throws Exception {
        var m = object.getClass().getDeclaredMethod(name); m.setAccessible(true);
        try { return m.invoke(object); } catch (InvocationTargetException e) { throw (Exception) e.getCause(); }
    }
    private static void check(boolean ok, String message) { if (!ok) throw new AssertionError(message); checks++; }
}
