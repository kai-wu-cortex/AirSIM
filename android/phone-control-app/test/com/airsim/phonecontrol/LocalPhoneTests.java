package com.airsim.phonecontrol;
import android.content.Context;
import java.util.*;

public final class LocalPhoneTests {
    static int checks;
    static void check(boolean ok,String why){if(!ok)throw new AssertionError(why);checks++;}
    static LocalPhonePresentation.Message message(String id,String address,String body,long date,int type,boolean read,int sub,String state){return new LocalPhonePresentation.Message(id,address,body,date,type,read,sub,state);}
    public static void main(String[] args)throws Exception{
        var labels = Map.of(7, "SIM 2", 19, "SIM 1", -1, "SIM 1", Integer.MAX_VALUE, "SIM 1");
        var oldLine = message("older", "10086", "A", 10, 1, false, 19, "");
        var newLine = message("newer", "10086", "B", 20, 1, false, 7, "");
        var thread = LocalPhonePresentation.threads(List.of(newLine, oldLine)).get(0);
        check(LocalPhonePresentation.simLabel(thread.latest(), labels).equals("SIM 2"), "slot from newest provider ID");
        check(thread.unread() == 2, "chip preserves unread total");
        for (int sub : new int[] {-1, 55, Integer.MAX_VALUE}) {
            check(LocalPhonePresentation.simLabel(message("unknown", "10086", "", 30, 1, false, sub, ""), labels).isEmpty(),
                    "missing, inactive and default subscription must not invent SIM 1");
        }
        Calendar clock = new GregorianCalendar(2026, Calendar.JANUARY, 1, 9, 41);
        long testClockNow = clock.getTimeInMillis();
        check(LocalPhonePresentation.threadTime(testClockNow, testClockNow).equals("09:41"), "compact local time");
        clock.add(Calendar.DAY_OF_MONTH, -1);
        check(LocalPhonePresentation.threadTime(clock.getTimeInMillis(), testClockNow).equals("昨天"), "yesterday crosses year");
        clock.add(Calendar.DAY_OF_MONTH, -1);
        check(LocalPhonePresentation.threadTime(clock.getTimeInMillis(), testClockNow).equals("25/12/30"), "older year");
        check(LocalPhonePresentation.peer("+86 138-0013-8000").equals("13800138000"),"CN formats group");
        check(!LocalPhonePresentation.peer("+1 2025550101").equals(LocalPhonePresentation.peer("2025550101")),"do not merge unrelated countries");
        check(LocalPhonePresentation.peer("CMHK_SIM").equals("CMHK_SIM"),"alphanumeric sender retained");
        check(!LocalPhonePresentation.peer("my-brand").equals(LocalPhonePresentation.peer("mybrand")),"do not normalize alphanumeric senders as phone numbers");
        long now=System.currentTimeMillis();
        var a=message("sms-1","+8613800138000","one",now,1,false,1,"sent");
        var b=message("sms-2","13800138000","two",now+1,1,false,2,"sent");
        var c=message("sms-3","10000","three",now-1,1,true,1,"sent");
        var groups=LocalPhonePresentation.threads(List.of(c,b,a));
        check(groups.size()==2&&groups.get(0).unread()==2,"threads and unread preserve two SIM messages");
        check(groups.get(0).latest().body().equals("two"),"latest and order");
        var out=message("local-1","13800138000","same",now,2,true,1,"sent");
        var provider=message("sms-4","+8613800138000","same",now+1000,2,true,1,"sent");
        check(LocalPhonePresentation.merge(List.of(provider),List.of(out)).size()==1,"confirmed provider copy deduplicated");
        var second=message("local-2","13800138000","same",now+1,2,true,1,"sent");
        check(LocalPhonePresentation.merge(List.of(provider),List.of(out,second)).size()==2,"one provider row cannot hide two sends");
        var otherSIM=message("sms-5","13800138000","same",now,2,true,2,"sent");
        check(LocalPhonePresentation.merge(List.of(otherSIM),List.of(out)).size()==2,"different SIM sends retained");
        var unconfirmed=message("local-3","13800138000","same",now,2,true,1,"unconfirmed");
        check(LocalPhonePresentation.merge(List.of(provider),List.of(unconfirmed)).size()==2,"do not guess unconfirmed success");
        Context context=new Context();LocalPhoneStore store=new LocalPhoneStore(context);
        String id=store.reserve("13800138000","hello","sim-a",1,now);
        check(store.outgoing().get(0).state().equals("sending"),"reservation persisted before send");
        store=new LocalPhoneStore(context.reopen());
        try{store.reserve("+8613800138000","hello","sim-a",1,now+1);throw new AssertionError("duplicate send allowed");}catch(IllegalStateException expected){checks++;}
        store.complete(id,false);
        check(store.outgoing().get(0).state().equals("unconfirmed"),"failure not labelled sent");
        try{store.reserve("13800138000","hello","sim-a",1,now+2);throw new AssertionError("unconfirmed retry allowed");}catch(IllegalStateException expected){checks++;}
        store.reserve("13800138000","hello","sim-b",2,now+3);
        check(store.outgoing().size()==2,"explicit other SIM independent");
        store.complete(id,true);check(store.outgoing().get(0).state().equals("sent"),"confirmed send");
        store.markRead(List.of(a));check(store.locallyRead(a.id())&&!store.locallyRead(b.id()),"read only observed IDs, not later messages");
        check(context.getSharedPreferences("standalone_sms",0).getString("records","absent").equals("absent"),"UI store cannot consume host queue");
        store.reserve("10000","expired","",-1,now-121000);
        check(store.outgoing().get(2).state().equals("unconfirmed"),"abandoned pending never displays success");
        store.draft("+8613800138000","draft survives reopen");
        check(new LocalPhoneStore(context.reopen()).draft("13800138000").equals("draft survives reopen"),"durable normalized draft");
        store.link(id,"sms-991");check(new LocalPhoneStore(context.reopen()).links().get(id).equals("sms-991"),"exact provider link survives restart");
        check(store.localHistory().stream().anyMatch(m->m.id().equals(id)&&m.state().equals("sent")),
                "a filtered provider must not hide a confirmed local send");
        check(store.localHistory().stream().anyMatch(m->m.type()==3),"draft remains visible without provider access");
        var restored=message("sms-991","13800138000","hello",now,2,true,1,"delivered");
        check(store.visibleHistory(List.of(restored)).stream().noneMatch(m->m.id().equals(id)),
                "restoring provider access must not show a duplicate local copy");
        store.hide(id);check(new LocalPhoneStore(context.reopen()).hidden().contains(id),"deletion tombstone survives restart");
        check(store.localHistory().stream().noneMatch(m->m.id().equals(id)),"local fallback respects hidden messages");
        String linked=store.reserve("10000","linked","",1,now);
        store.link(linked,"sms-992");
        store.hide("sms-992");
        check(store.localHistory().stream().noneMatch(m->m.id().equals(linked)),
                "provider tombstone still applies to its linked row when access is lost");
        String pending=store.reserve("10002","keep reservation","",-1,now);store.hide(pending);
        try{store.reserve("10002","keep reservation","",-1,now+1);throw new AssertionError("deleting pending bypasses reservation");}catch(IllegalStateException expected){checks++;}
        store.state(pending,"failed");store.reserve("10002","keep reservation","",-1,now+2);checks++;
        check(LocalMessagingPolicy.recipients("2025550101;2025550102;2025550101").size()==2,"group recipient dedup");
        try{LocalMessagingPolicy.recipients("not-a-number");throw new AssertionError("invalid recipient");}catch(IllegalArgumentException expected){checks++;}
        try{LocalMessagingPolicy.providerID("sms-1/../2");throw new AssertionError("provider ID traversal");}catch(IllegalArgumentException expected){checks++;}
        check(LocalMessagingPolicy.providerID("sms-42")==42,"exact provider ID");
        check(LocalSMSReceiptState.reduce(new int[]{-1,-1},new int[]{-1,-1}).equals("sending"),"no guessed success");
        check(LocalSMSReceiptState.reduce(new int[]{1,-1},new int[]{-1,-1}).equals("sending"),"wait for every segment");
        check(LocalSMSReceiptState.reduce(new int[]{1,1},new int[]{-1,-1}).equals("sent"),"sent does not imply delivered");
        check(LocalSMSReceiptState.reduce(new int[]{1,1},new int[]{1,-1}).equals("sent"),"partial delivery is not full delivery");
        check(LocalSMSReceiptState.reduce(new int[]{-1,-1},new int[]{1,1}).equals("delivered"),"delivery may arrive before sent callback");
        check(LocalSMSReceiptState.reduce(new int[]{1,1},new int[]{1,1}).equals("delivered"),"late sent receipt cannot downgrade delivery");
        check(LocalSMSReceiptState.reduce(new int[]{1,1},new int[]{0,1}).equals("undelivered"),"delivery failure not labelled send failure");
        check(LocalSMSReceiptState.reduce(new int[]{1,0},new int[]{-1,-1}).equals("failed"),"partial send failure remains failure");
        check(LocalSMSReceiptState.delivery(-1,-1)==-1,"missing PDU cannot prove delivery");
        check(LocalSMSReceiptState.delivery(-1,32)==-1,"carrier temporary delivery report remains pending");
        check(LocalSMSReceiptState.delivery(-1,64)==0,"carrier permanent error");
        check(LocalSMSReceiptState.delivery(-1,0)==1,"successful TP status");
        check(LocalSMSReceiptState.delivery(4,0)==0,"unsuccessful callback is not delivery");
        context.getSharedPreferences("local_phone_ui",0).failCommit=true;
        try{store.reserve("10001","write fails","",-1,now);throw new AssertionError("send allowed without reservation");}catch(IllegalStateException expected){checks++;}
        context.getSharedPreferences("local_phone_ui",0).failCommit=false;
        context.getSharedPreferences("local_phone_ui",0).edit().putString("outgoing","broken").commit();
        try{store.reserve("10001","corrupt ledger","",-1,now);throw new AssertionError("send allowed with corrupt reservation ledger");}catch(org.json.JSONException expected){checks++;}
        System.out.println("LocalPhoneTests passed: "+checks+" checks; no calls or SMS sent");
    }
}
