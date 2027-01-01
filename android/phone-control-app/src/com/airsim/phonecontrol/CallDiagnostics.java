package com.airsim.phonecontrol;

import android.content.Context;
import android.os.SystemClock;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.*;

/** Background observer only: never starts audio, requests privileges, dials or hangs up. */
final class CallDiagnostics {
    private static final ScheduledExecutorService worker=Executors.newSingleThreadScheduledExecutor(r -> {
        Thread t=new Thread(r,"airsim-call-diagnostics");t.setDaemon(true);return t;
    });
    private static final CallDiagnosticFlow flow=new CallDiagnosticFlow(BridgeLog::watchdog);
    private static final Set<String> live=new HashSet<>();
    private static ScheduledFuture<?> ticker;
    private static long savedAt;
    private static boolean restored;
    private static final String FILE="call-diagnostic-flow.txt";

    static void bearerReleased(Context context, String id) {
        Context app = context.getApplicationContext();
        worker.execute(() -> {
            if (flow.bearerReleased(id)) save(app, true);
        });
    }

    static void changed(Context context,String id,String direction,String state) {
        Context app=context.getApplicationContext();
        worker.execute(() -> {
            restore(app);
            flow.state(id,direction,state,SystemClock.elapsedRealtime());
            if("ended".equals(state))live.remove(id);else live.add(id);
            if(live.isEmpty()) {
                if(ticker!=null){ticker.cancel(false);ticker=null;}
            } else if(ticker==null || ticker.isDone()) {
                ticker=worker.scheduleWithFixedDelay(() -> sample(app),0,1,TimeUnit.SECONDS);
            }
            if ("ended".equals(state)) save(app, true);
        });
    }
    private static void sample(Context app) { sample(app, true); }
    private static void sample(Context app, boolean refresh) {
        try {
            var bridge=ShizukuBridgeManager.get(app);
            if(refresh) bridge.refreshBridgeStatus();
            var sample=bridge.diagnosticHealthSample();
            String transport=RemoteAudioSessionRegistry.diagnostic();
            long now=SystemClock.elapsedRealtime();
            for(String id:live) flow.sample(id,new CallDiagnosticFlow.Probe(bridge.privilegeConnected(),bridge.bridgeRunning(),
                    RemoteAudioSessionRegistry.ownsCall(id),transport,sample.report(),PCMRelayTelemetry.sample(id),sample.observedAt()),now);
            if(now-savedAt>=5000)save(app, false);
        } catch(Exception | LinkageError error){BridgeLog.error("call_flow_sample_failed",error);}
    }
    static void refresh(Context context, Runnable completed) {
        Context app=context.getApplicationContext();
        worker.execute(() -> restore(app));
        ShizukuBridgeManager.get(app).refreshDiagnosticStatus(() -> worker.execute(() -> {
            try { sample(app, false); save(app, true); }
            finally { new android.os.Handler(android.os.Looper.getMainLooper()).post(completed); }
        }));
    }
    static void load(Context context, Runnable completed) {
        Context app=context.getApplicationContext();
        worker.execute(() -> { restore(app); new android.os.Handler(android.os.Looper.getMainLooper()).post(completed); });
    }
    private static void restore(Context app) {
        if(restored)return;restored=true;
        try {
            var file=new java.io.File(app.getFilesDir(),"call-flow-history.bin");
            if(file.exists()&&file.length()<=128*1024)flow.restore(new android.util.AtomicFile(file).readFully());
        } catch(Exception | LinkageError error){BridgeLog.error("call_flow_restore_failed",error);}
    }
    static List<CallDiagnosticFlow.Snapshot> snapshots(){return flow.snapshots(SystemClock.elapsedRealtime());}
    static String export(Context context) {
        if(!snapshots().isEmpty())return flow.export(SystemClock.elapsedRealtime());
        try {
            var file=new java.io.File(context.getFilesDir(),FILE);
            if(file.length()<=128*1024)return "上次保存的流程（非实时）\n"
                    +new String(new android.util.AtomicFile(file).readFully(),StandardCharsets.UTF_8);
        } catch(Exception ignored){}
        return "暂无通话流程；下一次通话会自动开始检测。";
    }
    // Encode before startWrite: an incompatible runtime or failed snapshot must
    // never leave a partial file or cancel the fixed-delay sampling task.
    private static void write(Context app, String name, byte[] data) throws java.io.IOException {
        var file = new android.util.AtomicFile(new java.io.File(app.getFilesDir(), name));
        var stream = file.startWrite();
        try {
            stream.write(data);
            file.finishWrite(stream);
        } catch (java.io.IOException | RuntimeException | LinkageError failure) {
            file.failWrite(stream);
            throw failure;
        }
    }
    private static void save(Context app, boolean includeHistory) {
        long now = SystemClock.elapsedRealtime();
        try {
            write(app, FILE, flow.export(now).getBytes(StandardCharsets.UTF_8));
            savedAt = now;
        } catch (Exception | LinkageError error) { BridgeLog.error("call_flow_save_failed", error); }
        if (!includeHistory) return;
        try {
            write(app, "call-flow-history.bin", flow.history(now));
        } catch (Exception | LinkageError error) { BridgeLog.error("call_flow_history_failed", error); }
    }
}
