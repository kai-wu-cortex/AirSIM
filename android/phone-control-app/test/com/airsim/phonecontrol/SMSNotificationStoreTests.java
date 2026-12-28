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
        backlog();
        carrierPreviews(); carrierAmbiguity(); carrierCorrection();
        nativeFirst(); lateNative(); acknowledgedThenRestart(); repeatedAndDualSIM(); ambiguous();
        receivingLine(); lateLineAfterAck(); sameIDOnDifferentLines();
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
    private static JSONObject carrier(String id, boolean nativeSMS, String sender, String body,
                                      long time, String slot) throws Exception {
        return event(id, nativeSMS, time, slot).put("sender", sender).put("content", nativeSMS
                ? SMSNotificationFallback.unpad(body) : SMSNotificationFallback.notificationBody(body, null));
    }
    private static void backlog() throws Exception {
        long now = 1_800_000_000_000L, yesterday = now - 86_400_000L;
        var context = new Context();
        var store = new StandaloneSMSStore(context);
        var delayed = event("just-arrived",true,now,"SIM 1")
                .put("timestamp",java.time.Instant.ofEpochMilli(yesterday).toString());
        var message = store.ingest(delayed,true,now,"phone-A").message();
        check(message.getLong("received_at_ms")==now, "BLE payload carries actual receipt, not carrier time");
        check(!message.has("cloud_device_id"), "recipient never exposed to local payload");
        store.ingest(event("old",true,yesterday,"SIM 1"),true,yesterday,"phone-A");
        store.ingest(event("old-acked",true,yesterday,"SIM 2"),true,yesterday,"phone-A");
        store.acknowledge(new JSONArray().put("old-acked"));
        store = new StandaloneSMSStore(context.reopen());
        check(store.localMessages().getJSONObject(0).getLong("received_at_ms")==now, "receipt persists for LAN");
        check(store.cloudPending("phone-B",now).length()==0, "a different iPhone cannot flush an old queue");
        var pending = store.cloudPending("phone-A",now);
        check(pending.length()==2 && pending.getJSONObject(0).getLong("received_at_ms")==now,
                "same iPhone can still sync offline SMS and delayed carrier receipt");
        check(pending.getJSONObject(1).getLong("received_at_ms")==yesterday, "do not restamp backlog");
        check(!pending.getJSONObject(0).has("cloud_device_id"), "recipient stays private");
        check(store.localMessages().length()==2, "offline unread records retained");
        check(!store.ingest(event("old-acked",true,yesterday,"SIM 2"),true,now,"phone-A").firstDelivery(),
                "retired local ACK keeps its dedup ID");
        var legacy = event("prior",true,yesterday,"SIM 1");
        legacy.remove("sms_received_at");
        store.ingest(legacy,true,now);
        store.bindLegacyCloudRecipient("phone-A");
        check(store.cloudPending("phone-B",now).length()==0, "pre-upgrade pending SMS bound before replacing pairing");
        check(store.cloudPending("phone-A",now).length()==3, "legacy backlog retained for same phone");
        store.acknowledge(new JSONArray().put("prior").put("just-arrived"));
        check(store.cloudPending("phone-A",now).length()==2, "legacy ACK falls back to stored time, fresh ACK still eligible");
        check(store.cloudPending("phone-A",now+900_001).length()==1, "no late cloud re-alert after local ACK");
    }
    private static void carrierPreviews() throws Exception {
        var store = new StandaloneSMSStore(new Context());
        String body = "小知还在成长中。。";
        String padded = body + "\0".repeat(9);
        for (int i = 0; i < 6; i++) {
            long time = T + i * 10_000;
            long previewAt = time + (i == 5 ? 2_000 : 5_900);
            String prefix = i == 0 ? "" : "[" + (i + 1) + "条]";
            var n = store.ingest(carrier("pdu" + i, true, "10000", padded, time, "SIM 2"), true, time);
            var p = store.ingest(carrier("preview" + i, false, "中国电信", prefix + body,
                    previewAt, ""), true, previewAt);
            check(n.firstDelivery() && !p.firstDelivery() && !p.changed(), "one alert per PDU and MIUI preview");
            check(p.message().getString("delivery_id").equals("pdu" + i), "retain native delivery ID");
            check(p.message().getString("sender").equals("10000") && p.message().getString("sim_slot").equals("SIM 2"),
                    "retain native sender and SIM");
            check(p.message().getString("content").equals(body), "no trailing NUL or notification counter");
        }
        check(store.localMessages().length() == 6 && store.cloudPending().length() == 6,
                "six separate repeated SMS retained, no duplicate uploads");
    }
    private static void carrierAmbiguity() throws Exception {
        var store = new StandaloneSMSStore(new Context());
        store.ingest(carrier("n1", true, "10000", "余额", T, "SIM 1"), true, T);
        store.ingest(carrier("n2", true, "10001", "余额", T+200, "SIM 2"), true, T+200);
        var unknown = store.ingest(carrier("p", false, "中国电信", "[2条]余额", T+300, ""), true, T+300);
        check(unknown.firstDelivery() && unknown.message().getString("sender").equals("中国电信"),
                "two carrier numbers are ambiguous");
        var slot = store.ingest(carrier("p2", false, "中国电信", "[2条]余额", T+400, "SIM 2"), true, T+400);
        check(!slot.firstDelivery() && slot.message().getString("sender").equals("10001"),
                "prefer actual number over a guessed carrier default");
        check(store.ingest(carrier("p3", false, "Alice", "余额", T+500, ""), true, T+500).firstDelivery(),
                "a display name is not a match for a numeric sender by body alone");
        check(store.ingest(carrier("p4", false, "中国电信", "余额", T+600, "SIM 2"), true, T+600).firstDelivery(),
                "different explicit SIM cannot match remaining native receipt");
        check(store.ingest(carrier("p5", false, "中国电信", "账单", T+700, ""), true, T+700).firstDelivery(),
                "different content is a different SMS");
        check(store.ingest(carrier("p6", false, "中国电信", "余额", T+6_001, ""), true, T+6_001).firstDelivery(),
                "stale receipt is not evidence");
    }
    private static void carrierCorrection() throws Exception {
        var context = new Context();
        var store = new StandaloneSMSStore(context);
        store.ingest(carrier("p", false, "中国电信", "[6条]账单", T, "SIM 2"), true, T);
        store.markCloudSent("p");
        store.acknowledge(new JSONArray().put("p"));
        store = new StandaloneSMSStore(context.reopen());
        var late = store.ingest(carrier("n", true, "10000", "账单\0", T-2_000, ""), true, T+30_000);
        check(!late.firstDelivery() && late.changed(), "late native address corrects an acknowledged alias");
        check(late.message().getString("delivery_id").equals("p")
                && late.message().getString("sender").equals("10000")
                && late.message().getString("sim_slot").equals("SIM 2"), "stable ID, verified number, known SIM");
        check(store.cloudPending().length() == 0, "address correction should never alert twice");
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
    private static void receivingLine() throws Exception {
        var context = new Context();
        var store = new StandaloneSMSStore(context);
        var original = put(store, "preview", false, T, T, "");
        var nativeEvent = event("broadcast", true, T, "SIM 2").put("sim_number", "+8613800000000")
                .put("sim_sub_id", 0).put("sim_carrier", "示例电信");
        var update = store.ingest(nativeEvent, true, T + 500);
        check(update.changed() && !update.firstDelivery(), "native line enriches a matching preview once");
        store = new StandaloneSMSStore(context.reopen());
        check(!put(store, "broadcast", true, T, T + 600, "").changed(), "sparse replay cannot erase a snapshot");
        for (var row : new JSONObject[]{update.message(), store.localMessages().getJSONObject(0),
                                       store.cloudPending().getJSONObject(0)}) {
            check(row.getString("delivery_id").equals(original.message().getString("delivery_id"))
                    && row.getString("sim_slot").equals("SIM 2") && row.getInt("sim_sub_id") == 0
                    && row.getString("sim_number").equals("+8613800000000")
                    && row.getString("sim_carrier").equals("示例电信"), "BLE, LAN, pending sealed SMS retain the same line");
        }
        var unknown = store.ingest(event("unknown", true, T+6000, "").put("sim_sub_id", Integer.MAX_VALUE)
                .put("sim_number", JSONObject.NULL).put("sim_carrier", " "), true, T+6000).message();
        check(!unknown.has("sim_sub_id") && !unknown.has("sim_number") && !unknown.has("sim_carrier")
                && unknown.getString("sim_slot").isEmpty(), "unknown line stays unknown");
        check(!context.getSharedPreferences("standalone_sms", 0).getString("notification_receipts_v1", "")
                .contains("13800000000"), "dedup ledger retains no raw subscriber number");
    }
    private static void lateLineAfterAck() throws Exception {
        var context = new Context();
        var store = new StandaloneSMSStore(context);
        put(store, "inbox", true, T, T, "SIM 2");
        store.markCloudSent("inbox");
        store.acknowledge(new JSONArray().put("inbox"));
        store = new StandaloneSMSStore(context.reopen());
        var full = event("inbox", true, T, "SIM 2").put("sim_sub_id", 42).put("sim_number", "+8613800000000");
        var enriched = store.ingest(full, true, T+1000);
        check(enriched.changed() && !enriched.firstDelivery() && store.cloudPending().length() == 0
                && enriched.message().getInt("sim_sub_id") == 42, "late snapshot corrects a local ACK without a cloud re-alert");
        store.acknowledge(new JSONArray().put("inbox"));
        check(!store.ingest(full.put("sim_number", "13800000000"), true, T+2000).changed(),
                "equivalent national format is not a different line");
        check(store.localMessages().length() == 0, "do not resurrect a repeated snapshot");
        store.ingest(carrier("native", true, "10000", "余额", T + 3000, ""), true, T + 3000);
        store.markCloudSent("native");
        store.acknowledge(new JSONArray().put("native"));
        var alias = carrier("alias", false, "中国电信", "余额", T + 3000, "SIM 2").put("sim_sub_id", 42);
        check(!store.ingest(alias, true, T + 4000).changed(), "an alias cannot republish a pruned native SMS");
        var actual = carrier("native", true, "10000", "余额", T + 3000, "SIM 2").put("sim_sub_id", 42);
        check(store.ingest(actual, true, T + 5000).changed() && store.cloudPending().length() == 0,
                "the original phone number can still enrich the acknowledged SMS");
    }
    private static void sameIDOnDifferentLines() throws Exception {
        for (String key : new String[]{"sim_sub_id", "sim_number"}) {
            var context = new Context();
            var store = new StandaloneSMSStore(context);
            var first = event("shared", true, T, "SIM 1").put(key, key.equals("sim_number") ? "+12025550101" : 20);
            var second = event("shared", true, T, "SIM 1").put(key, key.equals("sim_number") ? "+12025550102" : 21);
            store.ingest(first, true, T);
            var separate = store.ingest(second, true, T);
            String alias = separate.message().getString("delivery_id");
            check(separate.firstDelivery() && !alias.equals("shared"), "same ID but different " + key + " is distinct");
            store = new StandaloneSMSStore(context.reopen());
            check(!store.ingest(second, true, T+100).changed() && !store.ingest(first, true, T+100).changed(),
                    "both identities survive restart for " + key);
            var preview = event("preview", false, T, "").put(key, second.get(key));
            check(store.ingest(preview, true, T+200).message().getString("delivery_id").equals(alias),
                    "cross-channel matching uses " + key);
            check(store.localMessages().length() == 2 && store.cloudPending().length() == 2, "retain both receiving lines");
        }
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
