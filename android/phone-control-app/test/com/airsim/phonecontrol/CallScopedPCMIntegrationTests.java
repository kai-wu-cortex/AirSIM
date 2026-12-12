package com.airsim.phonecontrol;

import android.content.Context;
import android.telecom.Call;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.*;
import java.util.function.BooleanSupplier;

/** Real authenticated TCP ingress with native-call state fixtures; no real calls. */
public final class CallScopedPCMIntegrationTests {
    static int checks;
    static void check(boolean value, String message) { checks++; if (!value) throw new AssertionError(message); }
    static void waitUntil(BooleanSupplier condition) throws Exception {
        long end=System.nanoTime()+TimeUnit.SECONDS.toNanos(3);
        while(!condition.getAsBoolean() && System.nanoTime()<end) Thread.sleep(10);
        check(condition.getAsBoolean(), "condition timed out");
    }
    static String signed(String agent, String backend, String nativeID) {
        long now=System.currentTimeMillis()/1000; String nonce=UUID.randomUUID().toString();
        String body=agent+"\n"+backend+"\n"+nativeID;
        String mac=VoWLANAuth.sign(new byte[32],VoWLANAuth.canonicalRequest("PCM","/v2/pcm/call",body.getBytes(StandardCharsets.UTF_8),now,nonce));
        return "AIRSIMVWL2 "+now+" "+nonce+" "+mac+" "+Base64.getEncoder().encodeToString(body.getBytes(StandardCharsets.UTF_8))+"\n";
    }
    static Socket open(int port,String preface)throws Exception {
        Socket peer=new Socket("127.0.0.1",port); peer.setSoTimeout(3000);
        peer.getOutputStream().write(preface.getBytes(StandardCharsets.US_ASCII));peer.getOutputStream().flush();return peer;
    }
    public static void main(String[] args)throws Exception {
        String vector="AIRSIMVWL2 1700000000 nonce-fixture-61 5ob73H0ZN_lcRsKuNiQpy9QMglP8OdkllgYFB_xP4pg YWdlbnQtdGVzdApiYWNrZW5kLXRlc3QKbmF0aXZlLXRlc3Q=\n";
        var parsed=VoWLANPCMProtocol.parseCall(vector);
        check(VoWLANAuth.verify(new byte[32],parsed.signature(),VoWLANPCMProtocol.canonical(parsed),1700000000L,1700000000L),"shared Swift/Java signed binding vector");
        RuntimeMode.standalone=true;
        Context context=new Context(); String agent=AndroidAgentIdentity.agentID(context);
        Call original=new Call(Call.STATE_ACTIVE), replacement=new Call(Call.STATE_RINGING);
        String id=CallRepository.add(original), nextID=CallRepository.add(replacement);
        var pool=Executors.newSingleThreadExecutor();
        CountDownLatch thirdAccepted=new CountDownLatch(1), allowThirdReady=new CountDownLatch(1);
        try(ServerSocket shell=new ServerSocket(7580,4,InetAddress.getByName("127.0.0.1"));
            VoWLANPCMRelay relay=new VoWLANPCMRelay(context)) {
            Future<?> backend=pool.submit(()->{
                try {
                    for(int i=0;i<4;i++)try(Socket pcm=shell.accept()) {
                        pcm.setSoTimeout(4000);
                        if(pcm.getInputStream().readNBytes(11).length!=11)throw new AssertionError("backend preface");
                        if(i==2){thirdAccepted.countDown();if(!allowThirdReady.await(3,TimeUnit.SECONDS))throw new AssertionError("race gate");}
                        pcm.getOutputStream().write(VoWLANPCMProtocol.READY.getBytes(StandardCharsets.US_ASCII));pcm.getOutputStream().flush();
                        byte[] chunk=new byte[320];int count;while((count=pcm.getInputStream().read(chunk))>=0){pcm.getOutputStream().write(chunk,0,count);pcm.getOutputStream().flush();}
                    }
                }catch(Exception e){throw new RuntimeException(e);}
            });
            int port=relay.start((Inet4Address)InetAddress.getByName("127.0.0.1"),0,new InetSocketAddress("127.0.0.1",7580));
            try(Socket wrong=open(port,signed("another-agent","backend-A",id))){check(wrong.getInputStream().read()==-1,"wrong agent denied");}
            try(Socket wrong=open(port,signed(agent,"backend-A","missing-instance"))){check(wrong.getInputStream().read()==-1,"unknown native instance denied");}
            String first=signed(agent,"backend-A",id);
            try(Socket peer=open(port,first)){
                check(VoWLANPCMProtocol.acceptReady(peer.getInputStream()),"scoped initial handshake");
                peer.getOutputStream().write(71);peer.getOutputStream().flush();check(peer.getInputStream().read()==71,"duplex PCM works");
                byte[] continuous=new byte[48000];new java.util.Random(61).nextBytes(continuous);
                long transferAt=System.nanoTime();
                peer.getOutputStream().write(continuous);peer.getOutputStream().flush();
                check(Arrays.equals(continuous,peer.getInputStream().readNBytes(continuous.length)),"three seconds of PCM survive both directions without corruption");
                check(System.nanoTime()-transferAt<TimeUnit.SECONDS.toNanos(3),"duplex relay must exceed realtime throughput despite costly pairing validation");
                check(VoWLANPairingStore.validations.get()<=2,"frame paths reuse validated pairing membership");
                try(Socket replay=open(port,first)){check(replay.getInputStream().read()==-1,"nonce replay denied");}
            }
            waitUntil(()->RemoteCallHangupGuard.lostCalls.contains(id) && !relay.hasActiveSession());
            check(original.getState()==Call.STATE_ACTIVE,"scoped proxy loss retains original carrier call");
            try(Socket peer=open(port,signed(agent,"backend-A",id))){
                check(VoWLANPCMProtocol.acceptReady(peer.getInputStream()),"same call reconnects");
                waitUntil(()->!RemoteCallHangupGuard.lostCalls.contains(id));
                check(RemoteCallAudioScope.SHARED.ownsCall(id),"reconnect owns exact native call");
                peer.getOutputStream().write(72);check(peer.getInputStream().read()==72,"reconnected duplex PCM works");
                VoWLANPairingStore.paired=false;
                check(peer.getInputStream().read()==-1,"revoked pairing closes audio");
            }
            waitUntil(()->!relay.hasActiveSession());VoWLANPairingStore.paired=true;
            // Carrier changes during shell handshake, before READY: no audio may escape.
            try(Socket peer=open(port,signed(agent,"backend-A",id))){
                check(thirdAccepted.await(2,TimeUnit.SECONDS),"third backend attached");
                original.setStateForTest(Call.STATE_DISCONNECTED);replacement.setStateForTest(Call.STATE_ACTIVE);
                allowThirdReady.countDown();
                check(peer.getInputStream().read()==-1,"replacement during handshake rejected before READY");
            }
            waitUntil(()->!relay.hasActiveSession());
            try(Socket stale=open(port,signed(agent,"backend-A",id))){check(stale.getInputStream().read()==-1,"old call cannot attach to replacement");}
            String valid=signed(agent,"backend-B",nextID);
            String tampered=valid.substring(0,valid.lastIndexOf(' ')+1)+Base64.getEncoder().encodeToString((agent+"\nbackend-B\n"+id).getBytes(StandardCharsets.UTF_8))+"\n";
            try(Socket stale=open(port,tampered)){check(stale.getInputStream().read()==-1,"call tuple covered by signature");}
            check(replacement.getState()==Call.STATE_ACTIVE,"rejected old socket cannot hang up replacement");
            replacement.setStateForTest(Call.STATE_HOLDING);
            Call third=new Call(Call.STATE_ACTIVE);String thirdID=CallRepository.add(third);
            try(Socket peer=open(port,signed(agent,"backend-C",thirdID))){
                check(VoWLANPCMProtocol.acceptReady(peer.getInputStream()),"next call attaches independently");
                peer.getOutputStream().write(73);check(peer.getInputStream().read()==73,"next call duplex");
                third.setStateForTest(Call.STATE_DISCONNECTED);replacement.setStateForTest(Call.STATE_ACTIVE);
                check(peer.getInputStream().read()==-1,"native replacement after READY closes idle stream");
            }finally{CallRepository.remove(third);RemoteCallHangupGuard.ownerBound(thirdID);}
            check(replacement.getState()==Call.STATE_ACTIVE,"replacement stream cleanup preserves new call");
            backend.get(3,TimeUnit.SECONDS);
        }finally{
            allowThirdReady.countDown();pool.shutdownNow();VoWLANPairingStore.paired=true;
            RemoteCallHangupGuard.ownerBound(id);RemoteCallHangupGuard.ownerBound(nextID);
            DirectCallOwnership.end(DirectCallOwnership.capture("127.0.0.1"),false);
            CallRepository.remove(original);CallRepository.remove(replacement);RuntimeMode.standalone=false;
        }
        System.out.println("CallScopedPCMIntegrationTests passed: "+checks+" checks");
    }
}
