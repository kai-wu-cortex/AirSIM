package com.airsim.phonecontrol;

import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;

public final class CallDiagnosticFlowTests {
    static int checks;
    static void check(boolean value,String message){checks++;if(!value)throw new AssertionError(message);}
    static CallDiagnosticFlow.Probe probe(long age,long down,long up,long forwarded,long generation) {
        return new CallDiagnosticFlow.Probe(true,true,true,"VoWLAN",
            "pcm=running pcm_initialized=true pcm_session_age_ms="+age+" pcm_stats_age_ms=100 pcm_failure=none pcm_cap_tx=telephony pcm_route=verified pcm_down_bytes="+down+" pcm_up_bytes="+up,
            new PCMRelayTelemetry.Sample(generation,true,up,forwarded));
    }
    static CallDiagnosticFlow.Node node(CallDiagnosticFlow f,int n,long now){return f.snapshots(now).get(0).nodes().get(n-1);}
    static void cloudSample(CallDiagnosticFlow flow,String id,long now,long written) {
        var relay = PCMRelayTelemetry.sample(id);
        var report = probe(Math.max(0,now-12000), now*16, written, relay.downBytes(), relay.generation()).report();
        flow.sample(id, new CallDiagnosticFlow.Probe(true,true,true,"云端",report,relay), now);
    }
    static void testCloudUplink() throws Exception {
        var log = new ArrayList<String>();
        var flow = new CallDiagnosticFlow(log::add);
        var packets = new AtomicLong(2);
        var invalid = new AtomicLong();
        var switching = new AtomicLong(2);
        var accepted = new AtomicLong();
        var down = new AtomicLong();
        String id = "cloud-call-test";
        flow.state(id,"outgoing","dialing",0);
        var early = PCMRelayTelemetry.begin(id, new AtomicLong(), down, "云端");
        PCMRelayTelemetry.observeCloud(early,packets,invalid,switching,true);
        PCMRelayTelemetry.ready(early);
        cloudSample(flow,id,5000,0);
        flow.state(id,"outgoing","active",6000);
        cloudSample(flow,id,6000,0);
        cloudSample(flow,id,11000,0);
        check(node(flow,7,11000).state() == CallDiagnosticFlow.State.WAITING,"no uplink required from receive-only media");
        PCMRelayTelemetry.end(early);
        var session = PCMRelayTelemetry.begin(id,accepted,down,"云端");
        PCMRelayTelemetry.observeCloud(session,packets,invalid,switching,false);
        cloudSample(flow,id,11500,0);
        PCMRelayTelemetry.ready(session);
        cloudSample(flow,id,12000,0);
        down.set(64000);
        cloudSample(flow,id,15999,0);
        check(node(flow,7,15999).state()!=CallDiagnosticFlow.State.ERROR,"grace starts on duplex readiness");
        cloudSample(flow,id,16000,0);
        check(node(flow,7,16000).state()==CallDiagnosticFlow.State.ERROR && node(flow,7,16000).evidence().contains("未收到二进制包"),
              "pre-duplex drops do not mask later absence of WebSocket data");
        check(node(flow,8,16000).state()==CallDiagnosticFlow.State.WARNING && node(flow,8,16000).evidence().contains("N7"),
              "missing input is not proof of a bad phone route");
        switching.incrementAndGet();packets.incrementAndGet();
        cloudSample(flow,id,16500,0);
        check(node(flow,7,16500).evidence().contains("切换时丢弃"),"identify dropped transition frames");
        invalid.incrementAndGet();packets.incrementAndGet();
        cloudSample(flow,id,17000,0);
        check(node(flow,7,17000).evidence().contains("无效包") && node(flow,7,17000).evidence().contains("收包 4"),
              "distinguish invalid frames from zero socket ingress");
        check(log.stream().filter(l -> l.contains("node=N7 state=ERROR")).count()==1,"no error churn on each sample");
        accepted.set(16000);packets.addAndGet(50);
        cloudSample(flow,id,18000,0);
        check(node(flow,7,18000).state()==CallDiagnosticFlow.State.OK && node(flow,7,18000).previousIssue().contains("无效包"),
              "recovered frames immediately clear live stall and preserve evidence");
        accepted.addAndGet(64000);packets.addAndGet(200);
        cloudSample(flow,id,22000,0);
        check(node(flow,7,22000).state()==CallDiagnosticFlow.State.OK && node(flow,8,22000).state()==CallDiagnosticFlow.State.ERROR
              && node(flow,8,22000).evidence().contains("写入持续未增加"),"valid inbound data with stalled write faults N8 only");
        accepted.addAndGet(16000);
        cloudSample(flow,id,23000,16000);
        check(node(flow,8,23000).state()==CallDiagnosticFlow.State.OK && !node(flow,8,23000).previousIssue().isEmpty(),
              "write recovery retains previous issue");
        cloudSample(flow,id,27000,16000);
        check(node(flow,7,27000).state()==CallDiagnosticFlow.State.ERROR && node(flow,8,27000).state()==CallDiagnosticFlow.State.WARNING,
              "past nonzero byte totals cannot hide a later stall");
        accepted.addAndGet(16000);
        cloudSample(flow,id,28000,32000);
        flow.state(id,"outgoing","held",28500);
        cloudSample(flow,id,36000,32000);
        flow.state(id,"outgoing","active",37000);
        cloudSample(flow,id,37000,32000);
        check(node(flow,7,37000).state()==CallDiagnosticFlow.State.OK && node(flow,8,37000).state()==CallDiagnosticFlow.State.OK,
              "hold resets both uplink clocks");
        PCMRelayTelemetry.end(session);
        var replacement = PCMRelayTelemetry.begin(id,new AtomicLong(),new AtomicLong(),"云端");
        PCMRelayTelemetry.observeCloud(replacement,new AtomicLong(),new AtomicLong(),new AtomicLong(),false);
        PCMRelayTelemetry.ready(replacement);
        cloudSample(flow,id,43000,0);
        check(node(flow,7,43000).state()==CallDiagnosticFlow.State.RUNNING,"socket replacement has its own grace period");
        flow.sample(id,new CallDiagnosticFlow.Probe(true,true,true,"云端","",PCMRelayTelemetry.sample(id)),47000);
        check(node(flow,7,47000).state()==CallDiagnosticFlow.State.ERROR && node(flow,8,47000).evidence().contains("N7"),
              "delayed bridge sample cannot mask a verified remote receive stall");
        flow.state(id,"outgoing","ended",48000);
        var restored = new CallDiagnosticFlow(ignored->{});
        restored.restore(flow.history(48000));
        check(node(restored,7,49000).state()==CallDiagnosticFlow.State.ERROR && restored.export(49000).contains("收包 0"),
              "terminal history keeps the fault and counters");
        check(!restored.export(49000).contains(id),"cloud diagnostics omit private call identifiers");
        PCMRelayTelemetry.end(replacement);
        for (String transport : List.of("VoBLE","VoWLAN")) {
            var local = new CallDiagnosticFlow(ignored->{});
            local.state(id,"outgoing","active",0);
            for (int ms : new int[]{500,6000}) {
                local.sample(id,new CallDiagnosticFlow.Probe(true,true,true,transport,"",
                        new PCMRelayTelemetry.Sample(1,true,0,1000,"ready",transport)),ms);
            }
            check(node(local,7,6000).state()!=CallDiagnosticFlow.State.ERROR,"cloud threshold isolated from "+transport);
        }
    }
    private static void testCloudPipelineEvidence() {
        for (String fault : List.of("silent","sparse","dequeue","loopback","write","exhausted","healthy","unknown")) {
            var flow = new CallDiagnosticFlow(ignored -> {});
            flow.state(fault, "outgoing", "active", 12000);
            var up = new AtomicLong();
            var session = PCMRelayTelemetry.begin(fault, up, new AtomicLong(), "云端");
            PCMRelayTelemetry.observeCloud(session,new AtomicLong(),new AtomicLong(),new AtomicLong(),false);
            var playback = new PCMRelayTelemetry.Playout();
            session.playout = playback;
            PCMRelayTelemetry.ready(session);
            for (int sec = 0; sec <= 15; sec++) {
                long now = 12000 + 1000L * sec;
                long frames = sec * (fault.equals("sparse") ? 1 : 50);
                up.set(320 * frames);
                playback.signalFrames = fault.equals("silent") ? Math.min(100, frames) : frames;
                playback.dequeuedFrames = fault.equals("dequeue") ? 0 : frames;
                playback.socketFrames = fault.equals("loopback") ? 0 : playback.dequeuedFrames;
                String report = probe(sec * 1000,sec * 16000, fault.equals("write") ? 0 : playback.socketFrames * 320,
                        0, 1).report();
                if (fault.equals("exhausted")) report += " pcm_tx_recovery=exhausted pcm_tx_reason=playback_write_stalled";
                if (fault.equals("silent")) report += " pcm_up_silent_ms=" + Math.max(0,(sec-2)*1000);
                if (fault.equals("unknown")) report = report.replace("pcm_route=verified","pcm_route=unverified");
                flow.sample(fault,new CallDiagnosticFlow.Probe(true,true,true,"云端",report,PCMRelayTelemetry.sample(fault)),now);
            }
            var n7 = node(flow,7,27000);
            var n8 = node(flow,8,27000);
            if (fault.equals("silent") || fault.equals("sparse")) {
                check(n7.state()==CallDiagnosticFlow.State.WARNING && n8.state()==CallDiagnosticFlow.State.WARNING,
                        fault + " was reported healthy or treated as a route failure");
            } else {
                check(n7.state()==CallDiagnosticFlow.State.OK, "local error propagated to N7");
                switch (fault) {
                    case "healthy" -> check(n8.state()==CallDiagnosticFlow.State.OK, "healthy TX");
                    case "unknown" -> check(n8.state()==CallDiagnosticFlow.State.WAITING, "hidden route treated as invalid");
                    case "dequeue" -> check(n8.state()==CallDiagnosticFlow.State.ERROR && n8.evidence().contains("出队"), "queue stall");
                    case "loopback" -> check(n8.state()==CallDiagnosticFlow.State.ERROR && n8.evidence().contains("回环"), "loopback stall");
                    case "write" -> check(n8.state()==CallDiagnosticFlow.State.ERROR && n8.evidence().contains("AudioTrack"), "device stall");
                    case "exhausted" -> check(n8.state()==CallDiagnosticFlow.State.ERROR && n8.evidence().contains("上限"), "lost exhausted TX evidence");
                }
            }
            PCMRelayTelemetry.end(session);
        }
    }

    public static void main(String[] args)throws Exception {
        testCloudPipelineEvidence();
        testCloudUplink();
        var cache=new PairingAuthorizationCache();var loads=new AtomicInteger();
        var pool=Executors.newFixedThreadPool(4);
        try {
            List<Future<?>> jobs=new ArrayList<>();
            for(int thread=0;thread<4;thread++)jobs.add(pool.submit(()->{
                for(int i=0;i<10000;i++)if(!cache.contains("revision1","owner",()->{loads.incrementAndGet();return Set.of("owner");}))throw new AssertionError("owner lost");
            }));
            for(var job:jobs)job.get(3,TimeUnit.SECONDS);
            check(loads.get()==1,"unchanged pairing validation must run once across concurrent frame/guard reads");
            check(!cache.contains("revision2","owner",()->{loads.incrementAndGet();return Set.of("other");}),"revocation takes effect on next read");
            check(cache.contains("revision2","other",()->{throw new AssertionError("unnecessary validation");}),"other pairing survives revocation");
            check(!cache.contains("cleared","other",Set::of),"clear invalidates cached membership");
        }finally{pool.shutdownNow();}
        var log=new ArrayList<String>();var f=new CallDiagnosticFlow(log::add);
        f.state("private-call-id","outgoing","dialing",0);
        f.state("private-call-id","outgoing","active",1000);
        var fallback = probe(1000,16000,16000,16000,1);
        f.sample("private-call-id",new CallDiagnosticFlow.Probe(true,true,true,"VoWLAN",
                fallback.report()+" output_fallback=true",fallback.relay()),2000);
        check(node(f,2,2000).state()==CallDiagnosticFlow.State.WARNING,"audible fallback must be visible");
        f.sample("private-call-id",new CallDiagnosticFlow.Probe(true,true,true,"VoWLAN",
                fallback.report()+" pcm_handsfree=permission",fallback.relay()),2100);
        check(node(f,4,2100).state()==CallDiagnosticFlow.State.WARNING,"redirect fallback not visible");
        var initialWarning = node(f,4,2100);
        f.sample("private-call-id",new CallDiagnosticFlow.Probe(true,true,true,"VoWLAN",
                fallback.report()+" pcm_handsfree=permission",fallback.relay()),2150);
        check(initialWarning.equals(node(f,4,2150)),"refresh must not reset fallback timestamp");
        f.sample("private-call-id",new CallDiagnosticFlow.Probe(true,true,true,"VoWLAN",
                fallback.report()+" pcm_handsfree=active pcm_profile=call_redirect pcm_cap_tx=missing",fallback.relay()),2200);
        check(node(f,4,2200).evidence().contains("重定向") && node(f,8,2200).state()==CallDiagnosticFlow.State.OK,
                "system redirect incorrectly blocked by missing legacy Tx");
        String mixed = fallback.report()+" pcm_handsfree=active pcm_profile=redirect_rx_standard_tx";
        f.sample("private-call-id",new CallDiagnosticFlow.Probe(true,true,true,"VoWLAN",
                mixed+" pcm_cap_tx=missing",fallback.relay()),2250);
        check(node(f,4,2250).evidence().contains("兼容上行") && node(f,8,2250).state()==CallDiagnosticFlow.State.ERROR,
                "mixed profile alone must not waive the Tx requirement");
        f.sample("private-call-id",new CallDiagnosticFlow.Probe(true,true,true,"VoWLAN",
                mixed+" pcm_cap_tx=missing pcm_route_observed=telephony",fallback.relay()),2300);
        check(node(f,8,2300).state()==CallDiagnosticFlow.State.OK,"live mixed route supersedes startup capability query");
        String adaptive = fallback.report()+" pcm_profile=adaptive_tx pcm_cap_tx=missing pcm_path_id=2";
        f.sample("private-call-id",new CallDiagnosticFlow.Probe(true,true,true,"VoWLAN",
                adaptive,fallback.relay()),2305);
        check(node(f,8,2305).state()==CallDiagnosticFlow.State.ERROR,"path hint alone cannot prove Telephony Tx");
        String verified = adaptive+" pcm_route_observed=telephony";
        f.sample("private-call-id",new CallDiagnosticFlow.Probe(true,true,true,"VoWLAN",
                verified,fallback.relay()),2310);
        check(node(f,8,2310).state()==CallDiagnosticFlow.State.OK,"verified adaptive Tx supersedes startup capability query");
        for (String bad : List.of("pcm_path_id=127", "pcm_path_id=130", "pcm_path_status=failed",
                "pcm_route=unknown", "pcm_up_bytes=0", "pcm_tx_recovery=exhausted")) {
            f.sample("private-call-id",new CallDiagnosticFlow.Probe(true,true,true,"VoWLAN",
                    verified+" "+bad,fallback.relay()),2320);
            check(node(f,8,2320).state()==CallDiagnosticFlow.State.ERROR,"invalid adaptive route evidence: "+bad);
        }
        f.sample("private-call-id",new CallDiagnosticFlow.Probe(true,true,true,"VoWLAN",
                verified+" pcm_tx_recovery=rebuilding",fallback.relay()),2330);
        check(node(f,8,2330).state()==CallDiagnosticFlow.State.WARNING,"active adaptive Tx recovery cannot be marked ready");
        f.sample("private-call-id",new CallDiagnosticFlow.Probe(true,true,true,"VoWLAN",
                fallback.report()+" pcm_handsfree=tx_route pcm_profile=standard",fallback.relay()),2350);
        check(node(f,4,2350).state()==CallDiagnosticFlow.State.WARNING && node(f,4,2350).evidence().contains("无法绑定电话发送端口")
                && node(f,4,2350).evidence().contains("回退"),"mixed Tx rejection hidden");
        f.sample("private-call-id",probe(10000,160000,32000,32000,1),11000);
        check(node(f,5,11000).state()==CallDiagnosticFlow.State.OK,"carrier capture has realtime throughput");
        check(node(f,6,11000).state()==CallDiagnosticFlow.State.WARNING,"relay bottleneck is a separate node");
        check(node(f,7,11000).state()==CallDiagnosticFlow.State.WARNING,"slow uplink must not pass merely because bytes advance");
        f.sample("private-call-id",probe(14000,224000,96000,96000,1),15000);
        check(node(f,6,15000).state()==CallDiagnosticFlow.State.OK,"recovered throughput updates current state");
        check(!node(f,6,15000).previousIssue().isEmpty(),"retain transient bottleneck evidence");
        f.sample("private-call-id",probe(0,0,0,0,2),16000);
        check(node(f,6,16000).state()==CallDiagnosticFlow.State.RUNNING,"reconnect resets rate baselines");
        f.state("private-call-id","outgoing","ended",17000);
        var ended=f.snapshots(17000).get(0);
        f.sample("private-call-id",probe(100000,900000,0,0,2),18000);
        f.state("private-call-id","outgoing","ended",19000);
        check(f.snapshots(19000).get(0).equals(ended),"late samples/duplicate terminal callbacks cannot rewrite completed flow");
        f.state("new","incoming","active",20000);
        f.sample("new",probe(60000,900000,900000,900000,1),21000);
        check(node(f,5,21000).state()==CallDiagnosticFlow.State.WAITING,"old PCM session cannot certify new call");
        check(node(f,6,21000).previousIssue().isEmpty(),"new call does not inherit previous errors");
        f.sample("new",new CallDiagnosticFlow.Probe(true,true,true,"VoWLAN","pcm_initialized=false pcm_session_age_ms=0 pcm_failure=uplink_error pcm_error_code=playback_failed",null),21500);
        check(node(f,8,21500).state()==CallDiagnosticFlow.State.WAITING,"previous closed bridge error is not attributed to new call before current media evidence");
        f.sample("new",new CallDiagnosticFlow.Probe(true,true,true,"cloud","pcm_initialized=true pcm_session_age_ms=2000 pcm_stats_age_ms=5001",null),22000);
        check(node(f,5,22000).state()==CallDiagnosticFlow.State.WAITING,"stale stats must remain unverified");
        f.state("new","incoming","held",23000);
        f.sample("new",probe(3000,16000,0,0,3),24000);
        check(node(f,3,24000).state()==CallDiagnosticFlow.State.RUNNING,"held call does not trigger false throughput failure");
        f.state("local","outgoing","active",25000);
        f.sample("local",new CallDiagnosticFlow.Probe(false,false,false,"none","",null),26000);
        f.state("local","outgoing","ended",27000);
        check(node(f,6,27000).state()==CallDiagnosticFlow.State.SKIPPED,"local-only call is not diagnosed as broken remote audio");
        f.state("denied","outgoing","active",28000);
        f.sample("denied",new CallDiagnosticFlow.Probe(false,false,false,"none","privileged_startup=timeout",null),29000);
        check(node(f,1,29000).state()==CallDiagnosticFlow.State.ERROR,"service startup timeout maps to privilege node");
        f.state("handshake","outgoing","active",29500);
        f.sample("handshake",new CallDiagnosticFlow.Probe(true,true,false,"VoWLAN","",
            new PCMRelayTelemetry.Sample(9,false,0,0,"failed")),29600);
        check(node(f,4,29600).state()==CallDiagnosticFlow.State.ERROR,"failed authenticated handshake is visible before media ownership");
        check(node(f,5,29600).state()==CallDiagnosticFlow.State.WAITING,"handshake failure is not mislabeled as successful capture");
        check(!f.export(30000).contains("private-call-id"),"export excludes raw call identity");
        check(log.stream().anyMatch(s->s.contains("node=N6 state=WARNING")),"node ids correlate with persisted transition logs");
        check(log.stream().noneMatch(s->s.contains("private-call-id")),"transition logs exclude call identifiers");
        for(int i=0;i<10;i++){f.state("ended"+i,"outgoing","dialing",30000+i);f.state("ended"+i,"outgoing","ended",31000+i);}
        check(f.snapshots(32000).size()<=6,"completed history is bounded");
        var timed=new CallDiagnosticFlow(ignored->{});
        timed.state("timed","outgoing","active",0);
        String base="pcm=running pcm_initialized=true pcm_failure=none pcm_route=verified pcm_session_age_ms=10000 ";
        timed.sample("timed",new CallDiagnosticFlow.Probe(true,true,true,"VoWLAN",base+"pcm_stats_age_ms=0 pcm_down_bytes=160000 pcm_up_bytes=160000",null,10000),10000);
        // UI/observer sees a report one second later than it was produced. Measure
        // counter deltas against the report timestamp, not the UI sampling time.
        timed.sample("timed",new CallDiagnosticFlow.Probe(true,true,true,"VoWLAN",base+"pcm_stats_age_ms=0 pcm_down_bytes=208000 pcm_up_bytes=208000",null,13000),14000);
        check(node(timed,5,14000).evidence().contains("16000 B/s"),"delayed sample uses its original measurement time");
        timed.sample("timed",new CallDiagnosticFlow.Probe(true,true,true,"VoWLAN",base+"pcm_stats_age_ms=0 pcm_down_bytes=208000 pcm_up_bytes=208000",null,13000),15000);
        check(node(timed,5,15000).state()==CallDiagnosticFlow.State.OK,"repeated cached sample does not create a false slowdown");
        timed.sample("timed",new CallDiagnosticFlow.Probe(true,true,false,"none","",null),15100);
        timed.state("timed","outgoing","ended",15300);
        check(node(timed,5,15300).state()==CallDiagnosticFlow.State.OK,"normal media-close before Telecom end retains completed capture evidence");
        check(node(timed,4,15300).state()==CallDiagnosticFlow.State.OK,"normal teardown does not mark completed handshake unexecuted");
        var interrupted=new CallDiagnosticFlow(ignored->{});
        interrupted.state("loss","outgoing","active",0);
        interrupted.sample("loss",probe(10000,160000,160000,160000,1),10000);
        interrupted.sample("loss",new CallDiagnosticFlow.Probe(true,true,false,"none","",null),11000);
        interrupted.sample("loss",new CallDiagnosticFlow.Probe(true,true,false,"none","",null),14000);
        check(node(interrupted,4,14000).state()==CallDiagnosticFlow.State.WARNING,"sustained media loss remains visible after terminal grace");
        var old=PCMRelayTelemetry.begin("test",new AtomicLong(2),new AtomicLong(3));
        var next=PCMRelayTelemetry.begin("test",new AtomicLong(4),new AtomicLong(5));PCMRelayTelemetry.end(old);
        check(PCMRelayTelemetry.sample("test").active(),"old socket closure cannot terminate replacement telemetry");
        check(PCMRelayTelemetry.sample("test").downBytes()==5,"replacement counters are isolated");PCMRelayTelemetry.end(next);
        for(String transport:List.of("VoWLAN","VoBLE","云端")) {
            // Redmi 9: dialing triggered a save on tick one, then 7.86 seconds
            // of connected media, less than the old eight-second rate window.
            var shortCall = new CallDiagnosticFlow(ignored -> {});
            shortCall.state("short","outgoing","dialing",0);
            shortCall.sample("short",new CallDiagnosticFlow.Probe(true,true,false,"","",null),8);
            check(shortCall.history(8).length == 8,"live call is not a completed history entry");
            shortCall.state("short","outgoing","active",3243);
            var firstFrames = new PCMRelayTelemetry.Sample(5,true,640,960,"ready",transport);
            shortCall.sample("short",new CallDiagnosticFlow.Probe(true,true,true,"","",firstFrames),4000);
            for(int n : new int[]{4,6,7})
                check(node(shortCall,n,4000).state()==CallDiagnosticFlow.State.OK,"relay does not wait for stats "+transport+" N"+n);
            for(int n : new int[]{5,8})
                check(node(shortCall,n,4000).state()==CallDiagnosticFlow.State.WAITING,"no inferred bridge evidence "+transport+" N"+n);
            var stats = probe(2000,32000,31500,31800,5);
            shortCall.sample("short",new CallDiagnosticFlow.Probe(true,true,true,"",stats.report(),
                new PCMRelayTelemetry.Sample(5,true,31500,31800,"ready",transport)),6300);
            shortCall.sample("short",new CallDiagnosticFlow.Probe(true,true,true,"","pcm_event=client_closed pcm_initialized=false",
                new PCMRelayTelemetry.Sample(5,false,31500,31800,"closed",transport)),10900);
            shortCall.state("short","outgoing","ended",11104);
            var past = new CallDiagnosticFlow(ignored -> {});
            past.restore(shortCall.history(11104));
            for(int n=4;n<=8;n++)
                check(node(past,n,12000).state()==CallDiagnosticFlow.State.OK,"short call must retain observed N"+n+" "+transport);
            var oneWay = new CallDiagnosticFlow(ignored -> {});
            oneWay.state("oneway","incoming","active",0);
            oneWay.sample("oneway",new CallDiagnosticFlow.Probe(true,true,true,"",probe(1000,16000,0,16000,2).report(),
                    new PCMRelayTelemetry.Sample(2,true,0,16000,"ready",transport)),1000);
            oneWay.state("oneway","incoming","ended",1600);
            for(int n : new int[]{7,8})
                check(node(oneWay,n,1600).state()==CallDiagnosticFlow.State.WARNING,"missing uplink cannot pass "+transport+" N"+n);
            var multi=new CallDiagnosticFlow(ignored->{});
            multi.state("call","outgoing","active",0);
            for(int time:new int[]{1000,10000}) {
                var original=probe(time,time*16,time*16,time*16,1);
                multi.sample("call",new CallDiagnosticFlow.Probe(true,true,true,"global-flags-ignored",original.report(),
                    new PCMRelayTelemetry.Sample(1,true,time*16,time*16,"ready",transport)),time);
            }
            var current=CallDiagnosticFlow.select(multi.snapshots(10000),false);
            check(current.transport().equals(transport),"call-bound transport label: "+transport);
            check(current.nodes().get(5).state()==CallDiagnosticFlow.State.OK,"downlink evidence for "+transport);
            check(current.nodes().get(6).state()==CallDiagnosticFlow.State.OK,"network receive evidence for "+transport);
            check(CallDiagnosticFlow.select(multi.snapshots(10000),true)==null,"live flow is not previous flow");
            multi.state("call","outgoing","ended",11000);
            byte[] history=multi.history(11000);
            var restored=new CallDiagnosticFlow(ignored->{});restored.restore(history);
            check(restored.snapshots(99999).equals(multi.snapshots(11000)),"history roundtrip freezes duration, transport and nodes");
            restored.state("next-call","incoming","ringing",12000);
            check(CallDiagnosticFlow.select(restored.snapshots(12000),false).sequence()==2,"restored sequence continues independently");
            check(CallDiagnosticFlow.select(restored.snapshots(12000),true).sequence()==1,"previous selector ignores new live call");
            check(!new String(history,java.nio.charset.StandardCharsets.ISO_8859_1).contains("next-call"),"history excludes raw IDs");
            var broken=new CallDiagnosticFlow(ignored->{});
            try {broken.restore(Arrays.copyOf(history,history.length-1));throw new AssertionError("corrupt history accepted");}
            catch(java.io.IOException expected){check(broken.snapshots(0).isEmpty(),"corrupt history cannot partially restore");}
            var empty=new CallDiagnosticFlow(ignored->{});
            empty.restore(restored.history(12000));
            check(CallDiagnosticFlow.select(empty.snapshots(12000),false)==null,"process restart does not fabricate live call or successful terminal state");
        }
        var concealed=new CallDiagnosticFlow(ignored->{});concealed.state("cloud","outgoing","active",0);
        for(int time:new int[]{1000,10000}) {
            var original=probe(time,time*16,time*16,time*16,1);
            concealed.sample("cloud",new CallDiagnosticFlow.Probe(true,true,true,"云端",original.report(),
                new PCMRelayTelemetry.Sample(1,true,0,time*16,"ready","云端")),time);
        }
        check(node(concealed,7,10000).state()==CallDiagnosticFlow.State.ERROR,"concealed bridge playback cannot certify receiving remote audio");
        var older=PCMRelayTelemetry.begin("switch",new AtomicLong(),new AtomicLong(),"VoBLE");
        var newer=PCMRelayTelemetry.begin("switch",new AtomicLong(),new AtomicLong(),"云端");
        PCMRelayTelemetry.bind("switch",older);PCMRelayTelemetry.end(older);
        check(PCMRelayTelemetry.sample("switch").transport().equals("云端"),"late old binding cannot replace newer live transport");
        PCMRelayTelemetry.end(newer);
        var overlapping=new CallDiagnosticFlow(ignored->{});
        overlapping.state("first","incoming","active",0);
        overlapping.state("waiting","incoming","ringing",100);
        overlapping.state("waiting","incoming","ended",200);
        overlapping.state("first","incoming","ended",300);
        check(CallDiagnosticFlow.select(overlapping.snapshots(300),true).sequence()==1,"previous call follows completion order, including call waiting");
        var restoredOverlap=new CallDiagnosticFlow(ignored->{});restoredOverlap.restore(overlapping.history(300));
        check(CallDiagnosticFlow.select(restoredOverlap.snapshots(400),true).sequence()==1,"completion order survives restart");
        System.out.println("CallDiagnosticFlowTests passed: "+checks+" checks");
    }
}
