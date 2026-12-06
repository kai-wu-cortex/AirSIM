package com.airsim.phonecontrol;

import android.content.Context;
import org.json.JSONArray;
import org.json.JSONObject;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;

public final class SMSNotificationStoreTests {
    private static final long T = 100_000;
    private static int checks;
    public static void main(String[] args) throws Exception {
        RelayEgressGate.shared.enableAfterRestore();
        nativeFirst(); lateNative(); acknowledgedThenRestart(); repeatedAndDualSIM(); ambiguous();
        notificationOnly(); identicalNativeIDs(); legacySlotCollision(); distinctMessages(); failedCommit(); concurrentArrival(); localMode(); legacy(); bounded();
        System.out.println("SMSNotificationStoreTests passed: " + checks + " checks (no SMS sent)");
    }
    private static JSONObject event(String id, boolean nativeSMS, long time, String sim) throws Exception {
        return new JSONObject().put("delivery_id", id).put("sender", "+85212345678").put("content", "same text")
                .put("timestamp", java.time.Instant.ofEpochMilli(time).toString()).put("sim_slot", sim)
                .put("sms_source", nativeSMS ? "native" : "notification").put("sms_received_at", time);
    }
    private static StandaloneSMSStore.Ingestion put(StandaloneSMSStore store, String id, boolean nativeSMS,
                                                   long time, long now, String sim) throws Exception {
        return store.ingest(event(id, nativeSMS, time, sim), true, now);
    }
    private static void nativeFirst() throws Exception {
        var store = new StandaloneSMSStore(new Context());
        check(put(store,"native",true,T,T,"SIM 2").firstDelivery(), "native delivery");
        var n=put(store,"notification",false,T+500,T+500,"");
        check(!n.firstDelivery() && !n.changed(), "no second publication");
        check(n.message().getString("delivery_id").equals("native"), "native canonical ID");
        check(store.localMessages().length()==1 && store.cloudPending().length()==1, "one row and upload");
        check(n.message().getString("sim_slot").equals("SIM 2"), "native SIM retained");
    }
    private static void lateNative() throws Exception {
        var store=new StandaloneSMSStore(new Context());
        put(store,"notification",false,T+500,T+500,"");
        var n=put(store,"native",true,T,T+30_000,"SIM 2");
        check(!n.firstDelivery() && n.changed(), "late native is enrichment");
        check(n.message().getString("delivery_id").equals("notification"), "stable already published ID");
        check(store.localMessages().length()==1, "late scanner no duplicate");
        check(store.cloudPending().getJSONObject(0).getString("sim_slot").equals("SIM 2"), "queued cloud copy enriched");
        check(!put(store,"native",true,T,T+31_000,"SIM 2").changed(), "broadcast/scanner replay");
        check(!n.message().toString().contains("sms_source") && !n.message().toString().contains("sms_received_at"), "internal metadata not exported");
    }
    private static void acknowledgedThenRestart() throws Exception {
        var context=new Context(); var store=new StandaloneSMSStore(context);
        put(store,"notification",false,T,T,"");
        store.markCloudSent("notification"); store.acknowledge(new JSONArray().put("notification"));
        check(store.localMessages().length()==0, "original acked and pruned");
        store=new StandaloneSMSStore(context.reopen());
        var n=put(store,"native",true,T,T+60_000,"SIM 2");
        check(!n.firstDelivery() && n.changed(), "restart retains correlation after ack");
        check(store.cloudPending().length()==0, "do not send second APNs");
        check(n.message().getString("delivery_id").equals("notification"), "keep read/delete identity on iPhone");
        store.acknowledge(new JSONArray().put("notification"));
        check(!put(store,"native",true,T,T+61_000,"SIM 2").changed(), "do not resurrect same enrichment repeatedly");
        check(!put(store,"notification",false,T,T+62_000,"").firstDelivery(), "notification repost after restart");
    }
    private static void repeatedAndDualSIM() throws Exception {
        var store=new StandaloneSMSStore(new Context());
        put(store,"n1",true,T,T,"SIM 1"); put(store,"p1",false,T,T,"");
        check(put(store,"n2",true,T+1000,T+1000,"SIM 2").firstDelivery(), "second native message on other SIM");
        put(store,"p2",false,T+1000,T+1000,"");
        check(store.localMessages().length()==2, "two real messages survive four observations");
        check(store.localMessages().getJSONObject(1).getString("sim_slot").equals("SIM 2"), "second SIM retained");
        check(put(store,"n3",true,T+2000,T+2000,"SIM 2").firstDelivery(), "same SIM repeated body also survives");
    }
    private static void ambiguous() throws Exception {
        var store=new StandaloneSMSStore(new Context());
        put(store,"n1",true,T,T,"SIM 1"); put(store,"n2",true,T+500,T+500,"SIM 2");
        check(put(store,"unknown",false,T+500,T+500,"").firstDelivery(), "ambiguous notification is not discarded");
        check(!put(store,"known",false,T+500,T+500,"SIM 2").firstDelivery(), "explicit notification SIM matches safely");
        check(store.localMessages().length()==3, "conservative ambiguity keeps data");
    }
    private static void notificationOnly() throws Exception {
        var context=new Context(); var store=new StandaloneSMSStore(context);
        put(store,"p1",false,T,T,""); store=new StandaloneSMSStore(context.reopen());
        check(!put(store,"p1",false,T,T+1000,"").firstDelivery(), "persistent exact repost dedup");
        check(put(store,"p2",false,T+1000,T+1000,"").firstDelivery(), "no five minute same-body suppression");
        check(store.localMessages().length()==2, "notification-only messages preserved");
    }
    private static void identicalNativeIDs() throws Exception {
        var context=new Context(); var store=new StandaloneSMSStore(context);
        put(store,"legacy-id",true,T,T,"SIM 1");
        var second=put(store,"legacy-id",true,T,T,"SIM 2");
        String alias=second.message().getString("delivery_id");
        check(second.firstDelivery() && !alias.equals("legacy-id"), "same carrier timestamp on two SIMs cannot collapse");
        check(!alias.contains("SIM") && !alias.endsWith("-2"), "alias does not expose slot");
        store=new StandaloneSMSStore(context.reopen());
        check(!put(store,"legacy-id",true,T,T+30_000,"SIM 1").firstDelivery(), "SIM 1 replay after collision");
        var replay=put(store,"legacy-id",true,T,T+30_000,"SIM 2");
        check(!replay.firstDelivery() && replay.message().getString("delivery_id").equals(alias), "SIM 2 alias persists across restart");
        check(store.localMessages().length()==2 && store.cloudPending().length()==2, "both real messages remain queued");
        check(!put(store,"notice-1",false,T,T+30_000,"SIM 1").firstDelivery(), "SIM 1 notification correlates separately");
        check(!put(store,"notice-2",false,T,T+30_000,"SIM 2").firstDelivery(), "SIM 2 notification correlates separately");
    }
    private static void legacySlotCollision() throws Exception {
        var store=new StandaloneSMSStore(new Context());
        var old=event("legacy",true,T,"SIM 1"); old.remove("sms_source"); old.remove("sms_received_at");
        store.ingest(old,true,T);
        put(store,"legacy",true,T,T,"SIM 2");
        check(!put(store,"legacy",true,T,T+1000,"SIM 1").firstDelivery(), "pre-ledger SIM 1 keeps original identity");
        check(!put(store,"legacy",true,T,T+1000,"SIM 2").firstDelivery(), "pre-ledger collision preserves SIM 2 identity");
        check(store.localMessages().length()==2, "pre-ledger collision does not multiply existing row");
    }
    private static void distinctMessages() throws Exception {
        var store=new StandaloneSMSStore(new Context()); put(store,"p1",false,T,T,"");
        check(put(store,"n1",true,T+6000,T+30_000,"SIM 1").firstDelivery(), "different receipt time");
        check(store.ingest(event("n2",true,T,"SIM 1").put("sender","10010"),true,T).firstDelivery(), "different sender");
        check(store.ingest(event("n3",true,T,"SIM 1").put("content","different"),true,T).firstDelivery(), "different body");
        var other=new StandaloneSMSStore(new Context());
        check(put(other,"n1",true,T,T,"SIM 1").firstDelivery(), "separate device store cannot correlate");
    }
    private static void failedCommit() throws Exception {
        var context=new Context(); var store=new StandaloneSMSStore(context);
        var preferences=context.getSharedPreferences("standalone_sms",0); preferences.failCommit=true;
        try { put(store,"p1",false,T,T,""); throw new AssertionError("commit failure hidden"); }
        catch (IllegalStateException expected) { checks++; }
        preferences.failCommit=false;
        check(put(store,"n1",true,T,T,"SIM 1").firstDelivery(), "failed save did not consume correlation");
    }
    private static void concurrentArrival() throws Exception {
        var store=new StandaloneSMSStore(new Context()); var start=new CountDownLatch(1);
        var alerts=new AtomicInteger(); var error=new AtomicReference<Throwable>();
        Thread[] threads=new Thread[2];
        for(int i=0;i<2;i++) { final boolean nativeSMS=i==0;
            threads[i]=new Thread(()->{try { start.await(); if(put(store,nativeSMS?"n":"p",nativeSMS,T,T,nativeSMS?"SIM 1":"").firstDelivery()) alerts.incrementAndGet(); }
                catch(Throwable e){ error.set(e); }}); threads[i].start(); }
        start.countDown(); for(var thread:threads) thread.join();
        if(error.get()!=null) throw new AssertionError(error.get());
        check(alerts.get()==1 && store.localMessages().length()==1, "concurrent paths use one durable identity");
    }
    private static void localMode() throws Exception {
        RelayEgressGate.shared.disableAndDrain(1000);
        var store=new StandaloneSMSStore(new Context()); put(store,"p",false,T,T,"");
        RelayEgressGate.shared.enableAfterRestore(); put(store,"n",true,T,T+30_000,"SIM 1");
        check(store.cloudPending().length()==0, "local-period SMS cannot become cloud backlog on enrichment");
    }
    private static void legacy() throws Exception {
        var store=new StandaloneSMSStore(new Context());
        var value=event("old",true,T,"SIM 1"); value.remove("sms_source"); value.remove("sms_received_at");
        check(store.add(value,true), "legacy producer unchanged");
        check(!store.add(value,true), "legacy ID dedup unchanged");
        store.acknowledge(new JSONArray().put("old")); store.markCloudSent("old");
        check(!store.add(value,true), "legacy tombstone unchanged");
    }
    private static void bounded() throws Exception {
        var context=new Context(); var receipts=new JSONArray();
        for(int i=0;i<512;i++) receipts.put(new JSONObject().put("canonical","x"+i).put("native","x"+i)
                .put("fingerprint","hash"+i).put("received",T).put("saved",T));
        context.getSharedPreferences("standalone_sms",0).edit().putString("notification_receipts_v1",receipts.toString()).commit();
        var store=new StandaloneSMSStore(context); put(store,"new",true,T,T,"SIM 1");
        String encoded=context.getSharedPreferences("standalone_sms",0).getString("notification_receipts_v1","");
        check(new JSONArray(encoded).length()==512, "receipt ledger bounded");
        check(!encoded.contains("same text") && !encoded.contains("85212345678"), "ledger does not duplicate SMS plaintext");
        put(store,"later",true,T+SMSNotificationFallback.RETAIN_MS+1,T+SMSNotificationFallback.RETAIN_MS+1,"SIM 1");
        check(new JSONArray(context.getSharedPreferences("standalone_sms",0).getString("notification_receipts_v1","")).length()==1, "old receipts expire");
    }
    private static void check(boolean ok,String label) { checks++; if(!ok) throw new AssertionError(label); }
}
