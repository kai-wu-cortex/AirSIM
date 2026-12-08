package com.airsim.phonecontrol;

import android.Manifest;
import android.app.*;
import android.content.*;
import android.content.pm.PackageManager;
import android.os.*;
import android.text.InputType;
import android.view.*;
import android.widget.*;
import java.util.*;
import java.util.concurrent.*;

/** Local SMS conversation within the existing Standalone app. */
public final class LocalSMSActivity extends Activity {
    private static final ExecutorService READS=Executors.newSingleThreadExecutor();
    private static final ExecutorService SENDS=Executors.newSingleThreadExecutor();
    private final Handler handler=new Handler(Looper.getMainLooper());
    private final Runnable poll=new Runnable(){public void run(){if(resumed){refresh();handler.postDelayed(this,2500);}}};
    private EditText address,body;
    private TextView send,sim,notice,title;
    private LinearLayout messages;
    private ScrollView scroll;
    private LocalPhoneStore store;
    private String peer="",simKey="",simTitle="系统默认短信卡",signature="",pendingID="",pendingBody="";
    private boolean resumed,loading,sending;
    private int generation;
    @Override protected void onCreate(Bundle state){LocalPhoneUI.theme(this);super.onCreate(state);if(!RuntimeMode.isStandalone(this)){finish();return;}store=new LocalPhoneStore(this);
        peer=state==null?getIntent().getStringExtra("address"):state.getString("peer","");if(peer==null)peer="";
        if(state!=null){simKey=state.getString("sim","");simTitle=state.getString("sim_title",simTitle);pendingID=state.getString("pending","");pendingBody=state.getString("pending_body","");}
        LinearLayout root=LocalPhoneUI.column(this);root.setBackgroundColor(LocalPhoneUI.bg(this));LocalPhoneUI.insets(this,root);
        LinearLayout header=LocalPhoneUI.row(this);header.setPadding(dp(8),dp(8),dp(16),dp(8));
        TextView back=LocalPhoneUI.iconButton(this,"back","返回短信列表",false);back.setBackground(LocalPhoneUI.ripple(this,android.graphics.Color.TRANSPARENT,24));back.setOnClickListener(v->finish());header.addView(back,new LinearLayout.LayoutParams(dp(48),dp(48)));
        header.addView(LocalPhoneUI.avatar(this),new LinearLayout.LayoutParams(dp(40),dp(40)));
        LinearLayout identity=LocalPhoneUI.column(this);title=LocalPhoneUI.text(this,peer.isEmpty()?"新短信":peer,20,LocalPhoneUI.textColor(this));title.setMaxLines(2);title.setTypeface(android.graphics.Typeface.create("sans-serif-medium",0));identity.addView(title);identity.addView(LocalPhoneUI.text(this,"短信",12,LocalPhoneUI.muted(this)));LinearLayout.LayoutParams tp=new LinearLayout.LayoutParams(0,-2,1);tp.setMarginStart(dp(12));header.addView(identity,tp);root.addView(header);
        address=LocalPhoneUI.input(this,"收件人号码",InputType.TYPE_CLASS_PHONE);address.setId(17101);address.setSingleLine(true);address.setText(state==null?peer:state.getString("address",peer));address.setEnabled(peer.isEmpty());address.setVisibility(peer.isEmpty()?View.VISIBLE:View.GONE);LinearLayout.LayoutParams ap=LocalPhoneUI.top(this,12);ap.setMargins(dp(16),dp(12),dp(16),0);root.addView(address,ap);
        notice=LocalPhoneUI.text(this,"",12,LocalPhoneUI.muted(this));notice.setPadding(dp(20),dp(4),dp(20),dp(4));root.addView(notice);
        messages=LocalPhoneUI.column(this);messages.setPadding(dp(16),dp(8),dp(16),dp(20));scroll=LocalPhoneUI.scroll(this,messages);root.addView(scroll,new LinearLayout.LayoutParams(-1,0,1));
        LinearLayout controls=LocalPhoneUI.column(this);controls.setPadding(dp(16),0,dp(16),dp(12));
        sim=LocalPhoneUI.button(this,simTitle+"  ▾",false);sim.setTextSize(12);sim.setBackground(LocalPhoneUI.ripple(this,android.graphics.Color.TRANSPARENT,24));sim.setGravity(Gravity.START|Gravity.CENTER_VERTICAL);sim.setPadding(dp(4),dp(8),dp(4),dp(8));LocalPhoneUI.leadingIcon(sim,"sim",LocalPhoneUI.muted(this));sim.setTextColor(LocalPhoneUI.muted(this));sim.setOnClickListener(v->chooseSIM());controls.addView(sim,new LinearLayout.LayoutParams(-1,-2));
        LinearLayout composer=LocalPhoneUI.row(this);composer.setGravity(Gravity.BOTTOM);
        body=LocalPhoneUI.input(this,"短信",InputType.TYPE_CLASS_TEXT|InputType.TYPE_TEXT_FLAG_MULTI_LINE|InputType.TYPE_TEXT_FLAG_CAP_SENTENCES);body.setId(17102);body.setMinLines(1);body.setMaxLines(5);body.setText(state==null?"":state.getString("body",""));composer.addView(body,new LinearLayout.LayoutParams(0,-2,1));
        send=LocalPhoneUI.button(this,"发送",true);send.setMinHeight(dp(56));send.setOnClickListener(v->send());LinearLayout.LayoutParams sp=new LinearLayout.LayoutParams(-2,-2);sp.setMarginStart(dp(8));composer.addView(send,sp);controls.addView(composer);root.addView(controls);setContentView(root);
        if(checkSelfPermission(Manifest.permission.READ_SMS)!=PackageManager.PERMISSION_GRANTED)notice.setText("未授权读取短信；仍可发送，历史短信需在系统权限中授权。");
    }
    private void chooseSIM(){DefaultCallAccount.Snapshot snapshot=DefaultCallAccount.snapshot(this);List<DefaultCallAccount.Account> accounts=new ArrayList<>();for(var a:snapshot.accounts())if(a.subscriptionId()>=0)accounts.add(a);
        String[] choices=new String[accounts.size()+1];choices[0]="系统默认短信卡";int selected=simKey.isEmpty()?0:-1;for(int i=0;i<accounts.size();i++){var a=accounts.get(i);choices[i+1]=a.label()+(a.number().isEmpty()?"":" · "+a.number());if(a.key().equals(simKey))selected=i+1;}
        new AlertDialog.Builder(this).setTitle("本次短信使用的 SIM").setSingleChoiceItems(choices,selected,(d,index)->{simKey=index==0?"":accounts.get(index-1).key();simTitle=choices[index];sim.setText(simTitle+"  ▾");d.dismiss();}).setNegativeButton("取消",null).show();
    }
    private void send(){if(sending)return;String recipient=SMSPayloadPolicy.normalizeDestination(peer.isEmpty()?address.getText().toString():peer);String content=body.getText().toString();
        if(recipient.isEmpty()||!SMSPayloadPolicy.validBody(content)){error("请输入有效号码和短信内容（最多 2000 字符）");return;}
        if(checkSelfPermission(Manifest.permission.SEND_SMS)!=PackageManager.PERMISSION_GRANTED){requestPermissions(new String[]{Manifest.permission.SEND_SMS},172);return;}
        final String selected=simKey;final String id;
        try{int sub=selected.isEmpty()?-1:DefaultCallAccount.smsSubscription(DefaultCallAccount.snapshot(this),selected);id=store.reserve(recipient,content,selected,sub,System.currentTimeMillis());}
        catch(Exception e){error(e.getMessage());return;}
        pendingID=id;pendingBody=content;sending=true;send.setEnabled(false);send.setText("发送中");sim.setEnabled(false);address.setEnabled(false);notice.setText("正在等待发送回执，请勿重复发送");
        final Context app=getApplicationContext();
        SENDS.execute(()->{AgentCommandDispatcher.Result result;
            try{result=SMSCommandExecutor.execute(app,new AgentCommand(id,"send_sms","",recipient,content,selected));}
            catch(RuntimeException e){result=AgentCommandDispatcher.Result.failure("未收到有效发送回执");}
            new LocalPhoneStore(app).complete(id,result.success());
            final AgentCommandDispatcher.Result completed=result;
            runOnUiThread(()->{if(isDestroyed()||isFinishing())return;sending=false;send.setEnabled(true);send.setText("发送");sim.setEnabled(true);address.setEnabled(peer.isEmpty());
                if(completed.success()){if(body.getText().toString().equals(content))body.setText("");notice.setText("已发送");if(peer.isEmpty()){peer=recipient;title.setText(peer);address.setVisibility(View.GONE);}}
                else{notice.setText("发送未确认，请先核对对方是否收到");error("发送未确认："+completed.error()+"\n未自动重发，请先核对对方是否收到。");}
                pendingID="";pendingBody="";signature="";refresh();
            });
        });
        signature="";refresh();
    }
    private void refresh(){if(loading||!resumed)return;loading=true;int token=++generation;String selectedPeer=peer.isEmpty()?address.getText().toString():peer;
        READS.execute(()->{List<LocalPhonePresentation.Message> selected=new ArrayList<>();String failure="";
            try{for(var message:LocalPhoneData.messages(this))if(LocalPhonePresentation.peer(message.address()).equals(LocalPhonePresentation.peer(selectedPeer)))selected.add(message);}
            catch(RuntimeException e){failure="系统暂未允许读取短信历史，请检查应用权限";for(var message:store.outgoing())if(LocalPhonePresentation.peer(message.address()).equals(LocalPhonePresentation.peer(selectedPeer)))selected.add(message);}
            Collections.sort(selected,Comparator.comparingLong(LocalPhonePresentation.Message::date));final String error=failure;
            runOnUiThread(()->{loading=false;if(!resumed||isDestroyed()||token!=generation||!LocalPhonePresentation.peer(selectedPeer).equals(LocalPhonePresentation.peer(peer.isEmpty()?address.getText().toString():peer)))return;if(!error.isEmpty())notice.setText(error);store.markRead(selected);recoverPending(selected);render(selected);});
        });
    }
    private void recoverPending(List<LocalPhonePresentation.Message> rows){if(pendingID.isEmpty()||sending)return;for(var row:store.outgoing())if(row.id().equals(pendingID)){
        if("sent".equals(row.state())){if(body.getText().toString().equals(pendingBody))body.setText("");notice.setText("已发送");pendingID="";pendingBody="";}
        else if("unconfirmed".equals(row.state()))notice.setText("发送未确认，请先核对对方是否收到");
    }}
    private void render(List<LocalPhonePresentation.Message> rows){String key=rows.toString();if(key.equals(signature))return;boolean initial=signature.isEmpty();boolean atBottom=scroll.getScrollY()+scroll.getHeight()>=messages.getHeight()-dp(80);int y=scroll.getScrollY();signature=key;messages.removeAllViews();
        for(var m:rows){boolean incoming=m.type()==1;LinearLayout row=LocalPhoneUI.column(this);row.setGravity(incoming?Gravity.START:Gravity.END);TextView time=LocalPhoneUI.text(this,LocalPhonePresentation.time(m.date()),12,LocalPhoneUI.muted(this));row.addView(time);
            TextView bubble=LocalPhoneUI.text(this,m.body(),16,incoming?LocalPhoneUI.textColor(this):LocalPhoneUI.onContainer(this));bubble.setTextIsSelectable(true);bubble.setPadding(dp(16),dp(12),dp(16),dp(12));bubble.setMaxWidth(Math.max(dp(180),(int)(scroll.getWidth()*.84)));bubble.setBackground(LocalPhoneUI.shape(this,incoming?LocalPhoneUI.surface(this):LocalPhoneUI.container(this),24));LinearLayout.LayoutParams bp=new LinearLayout.LayoutParams(-2,-2);bp.topMargin=dp(6);row.addView(bubble,bp);
            String slot=LocalPhoneData.simLabel(this,m.subscription());String label=incoming?slot:LocalPhonePresentation.stateLabel(m.state())+(slot.isEmpty()?"":" · "+slot);if(!label.isEmpty())row.addView(LocalPhoneUI.text(this,label,12,LocalPhoneUI.muted(this)),LocalPhoneUI.top(this,4));messages.addView(row,LocalPhoneUI.top(this,14));
        }
        if(rows.isEmpty()){LinearLayout empty=LocalPhoneUI.column(this);empty.setGravity(Gravity.CENTER);empty.setPadding(dp(20),dp(48),dp(20),dp(48));empty.addView(LocalPhoneUI.avatar(this),new LinearLayout.LayoutParams(dp(64),dp(64)));TextView caption=LocalPhoneUI.text(this,"发送一条短信开始会话",16,LocalPhoneUI.muted(this));caption.setGravity(Gravity.CENTER);empty.addView(caption,LocalPhoneUI.top(this,16));messages.addView(empty);}scroll.post(()->{if(initial||atBottom)scroll.fullScroll(View.FOCUS_DOWN);else scroll.scrollTo(0,y);});
    }
    private void error(String message){new AlertDialog.Builder(this).setTitle("提示").setMessage(message==null?"暂时无法完成，请稍后重试":message).setPositiveButton("确定",null).show();}
    @Override protected void onResume(){super.onResume();resumed=true;handler.post(poll);}
    @Override protected void onPause(){resumed=false;generation++;handler.removeCallbacks(poll);super.onPause();}
    @Override protected void onSaveInstanceState(Bundle out){out.putString("peer",peer);out.putString("address",address.getText().toString());out.putString("body",body.getText().toString());out.putString("sim",simKey);out.putString("sim_title",simTitle);out.putString("pending",pendingID);out.putString("pending_body",pendingBody);super.onSaveInstanceState(out);}
    private int dp(int n){return LocalPhoneUI.dp(this,n);}
}
