package com.airsim.phonecontrol;

import android.content.Context;
import android.content.SharedPreferences;
import org.json.*;
import java.util.*;

/** Local UI state only; separate from StandaloneSMSStore and Relay receipt queues. */
final class LocalPhoneStore {
    private static final Object LOCK=new Object();
    private final SharedPreferences prefs;
    LocalPhoneStore(Context context) { prefs=context.getSharedPreferences("local_phone_ui",Context.MODE_PRIVATE); }
    List<LocalPhonePresentation.Message> outgoing() {
        synchronized(LOCK) {
            List<LocalPhonePresentation.Message> result=new ArrayList<>();
            JSONArray rows=rows();
            for(int i=0;i<rows.length();i++) {
                JSONObject row=rows.optJSONObject(i); if(row==null)continue;
                String state=row.optString("state");
                if("sending".equals(state)&&System.currentTimeMillis()-row.optLong("date")>120_000)state="unconfirmed";
                result.add(new LocalPhonePresentation.Message(row.optString("id"),row.optString("address"),row.optString("body"),row.optLong("date"),2,true,row.optInt("subscription",-1),state));
            }
            return result;
        }
    }
    String reserve(String address,String body,String sim,int subscription,long now) throws Exception {
        synchronized(LOCK) {
            // Fail closed before sending when the persisted attempt ledger is corrupt.
            JSONArray rows=new JSONArray(prefs.getString("outgoing","[]"));
            for(int i=0;i<rows.length();i++) {
                JSONObject row=rows.getJSONObject(i);
                if(!"sent".equals(row.optString("state")) && now-row.optLong("date")<120_000
                    && LocalPhonePresentation.peer(address).equals(LocalPhonePresentation.peer(row.optString("address")))
                    && body.equals(row.optString("body")) && sim.equals(row.optString("sim")))
                    throw new IllegalStateException("这条短信仍在等待确认，请勿重复发送。请先核对对方是否收到，稍后再试。");
            }
            String id="local-"+UUID.randomUUID();
            rows.put(new JSONObject().put("id",id).put("address",address).put("body",body).put("date",now)
                .put("sim",sim).put("subscription",subscription).put("state","sending"));
            while(rows.length()>200)rows.remove(0);
            if(!prefs.edit().putString("outgoing",rows.toString()).commit()) throw new IllegalStateException("无法保存发送状态，请稍后重试");
            return id;
        }
    }
    void complete(String id,boolean success) {
        synchronized(LOCK) {
            try { JSONArray rows=rows();for(int i=0;i<rows.length();i++) {
                JSONObject row=rows.getJSONObject(i);if(id.equals(row.optString("id")))row.put("state",success?"sent":"unconfirmed");
            } prefs.edit().putString("outgoing",rows.toString()).commit(); } catch(Exception ignored) { /* pending persists as unconfirmed */ }
        }
    }
    boolean locallyRead(String id) { synchronized(LOCK) { JSONArray ids=readIDs();for(int i=0;i<ids.length();i++)if(id.equals(ids.optString(i)))return true;return false; } }
    Set<String> readSnapshot() { synchronized(LOCK) { Set<String> ids=new HashSet<>();JSONArray values=readIDs();for(int i=0;i<values.length();i++)ids.add(values.optString(i));return ids; } }
    void markRead(List<LocalPhonePresentation.Message> messages) {
        synchronized(LOCK) {
            LinkedHashSet<String> ids=new LinkedHashSet<>();JSONArray old=readIDs();for(int i=0;i<old.length();i++)ids.add(old.optString(i));
            for(var message:messages)if(message.type()==1)ids.add(message.id());
            while(ids.size()>2000)ids.remove(ids.iterator().next());
            JSONArray value=new JSONArray();for(String id:ids)value.put(id);prefs.edit().putString("read_ids",value.toString()).apply();
        }
    }
    private JSONArray rows(){try{return new JSONArray(prefs.getString("outgoing","[]"));}catch(Exception e){return new JSONArray();}}
    private JSONArray readIDs(){try{return new JSONArray(prefs.getString("read_ids","[]"));}catch(Exception e){return new JSONArray();}}
}
