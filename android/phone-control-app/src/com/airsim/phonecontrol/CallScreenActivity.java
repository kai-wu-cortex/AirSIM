package com.airsim.phonecontrol;

import android.app.*;
import android.content.*;
import android.os.*;
import android.telecom.Call;
import android.telecom.CallAudioState;
import android.view.*;
import android.widget.*;
import java.util.*;

/**
 * Native call UI; each action targets its exact Telecom call and never changes an Agent command.
 */
public final class CallScreenActivity extends Activity {
  static final String EXTRA_CALL_ID = "com.airsim.phonecontrol.SCREEN_CALL_ID";
  private final Handler handler = new Handler(Looper.getMainLooper());
  private final Runnable refresh =
      new Runnable() {
        public void run() {
          updateCall();
          if (!isFinishing()) handler.postDelayed(this, 500);
        }
      };
  private String callID = "", shownPeer = "";
  private TextView title,
      number,
      status,
      sim,
      answer,
      reject,
      end,
      mute,
      route,
      hold,
      merge,
      keypadToggle,
      reply;
  private LinearLayout calls, keypad;
  private ProgressBar progress;
  private AlertDialog accountDialog;

  @Override
  protected void onCreate(Bundle state) {
    LocalPhoneUI.theme(this);
    super.onCreate(state);
    setShowWhenLocked(true);
    setTurnScreenOn(true);
    callID =
        state == null
            ? getIntent().getStringExtra(EXTRA_CALL_ID)
            : state.getString("call_id", getIntent().getStringExtra(EXTRA_CALL_ID));
    if (callID == null || callID.isEmpty()) {
      finish();
      return;
    }
    LinearLayout root = LocalPhoneUI.column(this);
    root.setPadding(dp(20), dp(12), dp(20), dp(20));
    root.setBackgroundColor(LocalPhoneUI.bg(this));
    LocalPhoneUI.insets(this, root);
    TextView back = LocalPhoneUI.button(this, "‹ 收起通话", false);
    back.setOnClickListener(v -> finish());
    root.addView(back);
    ScrollView scroll = new ScrollView(this);
    LinearLayout body = LocalPhoneUI.column(this);
    body.setGravity(Gravity.CENTER_HORIZONTAL);
    scroll.addView(body);
    root.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));
    ImageView avatar = LocalPhoneUI.avatar(this);
    LinearLayout.LayoutParams av = new LinearLayout.LayoutParams(dp(88), dp(88));
    av.topMargin = dp(24);
    body.addView(avatar, av);
    title = label(body, "AirSIM 通话", 30, 20);
    number = label(body, "", 18, 4);
    sim = label(body, "", 13, 8);
    status = label(body, "", 18, 12);
    progress = new ProgressBar(this);
    body.addView(progress, new LinearLayout.LayoutParams(dp(28), dp(28)));
    calls = LocalPhoneUI.column(this);
    body.addView(calls, LocalPhoneUI.top(this, 12));
    LinearLayout first = LocalPhoneUI.row(this);
    mute =
        control(
            first,
            "静音",
            () -> {
              CallAudioState a = AirSIMInCallService.localAudioState();
              if (a == null) throw new IllegalStateException("通话音频尚未就绪");
              AirSIMInCallService.localMicrophoneMuted(!a.isMuted());
            });
    route = control(first, "音频", this::chooseAudio);
    hold = control(first, "保持", () -> LocalCallController.hold(callID));
    body.addView(first, LocalPhoneUI.top(this, 20));
    LinearLayout second = LocalPhoneUI.row(this);
    keypadToggle =
        control(
            second,
            "拨号键盘",
            () ->
                keypad.setVisibility(
                    keypad.getVisibility() == View.VISIBLE ? View.GONE : View.VISIBLE));
    merge = control(second, "合并通话", this::mergeCalls);
    control(
        second,
        "更多",
        () ->
            new AlertDialog.Builder(this)
                .setItems(
                    new String[] {"添加通话", "查看短信"},
                    (d, i) ->
                        unlocked(
                            () ->
                                startActivity(
                                    new Intent(this, MainActivity.class)
                                        .addFlags(
                                            Intent.FLAG_ACTIVITY_CLEAR_TOP
                                                | Intent.FLAG_ACTIVITY_SINGLE_TOP)
                                        .putExtra(
                                            "local_open_page", i == 0 ? "CALLS" : "MESSAGES"))))
                .show());
    body.addView(second, LocalPhoneUI.top(this, 8));
    keypad = LocalPhoneUI.column(this);
    String[] keys = {"1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"};
    for (int r = 0; r < 4; r++) {
      LinearLayout line = LocalPhoneUI.row(this);
      for (int c = 0; c < 3; c++) {
        char digit = keys[r * 3 + c].charAt(0);
        TextView key = LocalPhoneUI.button(this, String.valueOf(digit), false);
        key.setTextSize(26);
        key.setOnTouchListener(
            (v, event) -> {
              if (event.getActionMasked() == MotionEvent.ACTION_DOWN) {
                v.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP);
                act(() -> LocalCallController.tone(callID, digit, true));
                return true;
              }
              if (event.getActionMasked() == MotionEvent.ACTION_UP
                  || event.getActionMasked() == MotionEvent.ACTION_CANCEL) {
                Call call = CallRepository.localCall(callID);
                if (call != null) act(call::stopDtmfTone);
                v.performClick();
                return true;
              }
              return true;
            });
        line.addView(key, new LinearLayout.LayoutParams(0, dp(56), 1));
      }
      keypad.addView(line, LocalPhoneUI.top(this, 4));
    }
    keypad.setVisibility(View.GONE);
    body.addView(keypad, LocalPhoneUI.top(this, 12));
    LinearLayout incoming = LocalPhoneUI.row(this);
    answer =
        control(
            incoming,
            "接听",
            () ->
                LocalCallController.require(callID)
                    .answer(android.telecom.VideoProfile.STATE_AUDIO_ONLY));
    reject = control(incoming, "拒接", () -> LocalCallController.require(callID).reject(false, null));
    reply = control(incoming, "短信拒接", this::rejectMessage);
    root.addView(incoming, LocalPhoneUI.top(this, 12));
    end = LocalPhoneUI.button(this, "挂断", true);
    end.setBackground(LocalPhoneUI.ripple(this, LocalPhoneUI.error(this), 28));
    end.setTextColor(LocalPhoneUI.bg(this));
    end.setOnClickListener(v -> act(() -> LocalCallController.require(callID).disconnect()));
    root.addView(end, LocalPhoneUI.top(this, 8));
    setContentView(root);
    updateCall();
  }

  private TextView label(LinearLayout parent, String text, int size, int margin) {
    TextView t = LocalPhoneUI.text(this, text, size, LocalPhoneUI.textColor(this));
    t.setGravity(Gravity.CENTER);
    parent.addView(t, LocalPhoneUI.top(this, margin));
    return t;
  }

  private TextView control(LinearLayout parent, String text, Runnable action) {
    TextView t = LocalPhoneUI.button(this, text, false);
    t.setOnClickListener(v -> act(action));
    LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(0, dp(60), 1);
    p.setMargins(dp(3), 0, dp(3), 0);
    parent.addView(t, p);
    return t;
  }

  private void act(Runnable action) {
    try {
      action.run();
    } catch (RuntimeException error) {
      Toast.makeText(
              this,
              error.getMessage() == null ? "暂时无法完成此操作" : error.getMessage(),
              Toast.LENGTH_SHORT)
          .show();
    }
  }

  private void unlocked(Runnable action) {
    KeyguardManager keyguard = getSystemService(KeyguardManager.class);
    if (keyguard != null && keyguard.isKeyguardLocked())
      keyguard.requestDismissKeyguard(
          this,
          new KeyguardManager.KeyguardDismissCallback() {
            @Override
            public void onDismissSucceeded() {
              action.run();
            }
          });
    else action.run();
  }

  private void updateCall() {
    Call call = CallRepository.localCall(callID);
    if (call == null
        || call.getState() == Call.STATE_DISCONNECTED
        || call.getState() == Call.STATE_DISCONNECTING) {
      var live = LocalCallController.liveIDs();
      if (live.isEmpty()) {
        finish();
        return;
      }
      callID = live.get(0);
      call = CallRepository.localCall(callID);
    }
    if (call == null) {
      finish();
      return;
    }
    int state = call.getState();
    if (state == Call.STATE_SELECT_PHONE_ACCOUNT) chooseAccount();
    String peer = CallRepository.number(callID);
    if (!peer.equals(shownPeer)) {
      shownPeer = peer;
      title.setText(LocalContacts.name(this, peer));
      number.setText(peer);
      number.setVisibility(title.getText().toString().equals(peer) ? View.GONE : View.VISIBLE);
    }
    if (peer.isEmpty()) {
      title.setText(call.getChildren().isEmpty() ? "未知号码" : "电话会议");
      number.setText("");
    }
    boolean ringing = state == Call.STATE_RINGING,
        connecting = "dialing".equals(TelecomStateMapper.toWireState(state));
    long since = call.getDetails() == null ? 0 : call.getDetails().getConnectTimeMillis();
    long seconds = since > 0 ? Math.max(0, (System.currentTimeMillis() - since) / 1000) : 0;
    status.setText(
        ringing
            ? "来电"
            : connecting
                ? "正在呼叫 · 等待接听"
                : state == Call.STATE_HOLDING
                    ? "通话已保持"
                    : String.format(
                        Locale.getDefault(), "通话中 %02d:%02d", seconds / 60, seconds % 60));
    progress.setVisibility(connecting ? View.VISIBLE : View.GONE);
    answer.setVisibility(ringing ? View.VISIBLE : View.GONE);
    reject.setVisibility(ringing ? View.VISIBLE : View.GONE);
    end.setVisibility(ringing ? View.GONE : View.VISIBLE);
    reply.setVisibility(ringing ? View.VISIBLE : View.GONE);
    reply.setEnabled(
        ringing && LocalCallController.can(call, Call.Details.CAPABILITY_RESPOND_VIA_TEXT));
    int slot =
        call.getDetails() == null
            ? -1
            : DefaultCallAccount.slotIndex(this, call.getDetails().getAccountHandle());
    sim.setText(slot >= 0 ? "SIM " + (slot + 1) : "");
    CallAudioState audio = AirSIMInCallService.localAudioState();
    mute.setEnabled(!ringing && audio != null);
    mute.setText(audio != null && audio.isMuted() ? "取消静音" : "静音");
    route.setEnabled(audio != null);
    route.setText(
        audio == null
            ? "音频"
            : audio.getRoute() == CallAudioState.ROUTE_SPEAKER
                ? "扬声器"
                : audio.getRoute() == CallAudioState.ROUTE_BLUETOOTH ? "蓝牙" : "听筒／耳机");
    hold.setEnabled(
        state == Call.STATE_HOLDING
            || (state == Call.STATE_ACTIVE
                && LocalCallController.can(call, Call.Details.CAPABILITY_HOLD)));
    hold.setText(state == Call.STATE_HOLDING ? "恢复" : "保持");
    merge.setEnabled(!call.getConferenceableCalls().isEmpty());
    keypadToggle.setEnabled(state == Call.STATE_ACTIVE);
    for (TextView control : new TextView[] {mute, route, hold, merge, keypadToggle, reply})
      control.setAlpha(control.isEnabled() ? 1f : .4f);
    String signature =
        LocalCallController.liveIDs().stream()
                .map(id -> id + ":" + CallRepository.state(id))
                .collect(java.util.stream.Collectors.toList())
                .toString()
            + callID;
    if (!signature.equals(calls.getTag())) {
      calls.setTag(signature);
      calls.removeAllViews();
      for (String id : LocalCallController.liveIDs()) {
        if (id.equals(callID)) continue;
        TextView other =
            LocalPhoneUI.button(
                this,
                CallRepository.number(id)
                    + " · "
                    + (CallRepository.state(id) == Call.STATE_RINGING
                        ? "来电"
                        : CallRepository.state(id) == Call.STATE_HOLDING ? "已保持" : "另一通电话"),
                false);
        other.setOnClickListener(
            v -> {
              callID = id;
              shownPeer = "";
              updateCall();
            });
        calls.addView(other, LocalPhoneUI.top(this, 4));
      }
    }
  }

  private void rejectMessage() {
    String target = callID;
    new AlertDialog.Builder(this)
        .setTitle("拒接并发送短信")
        .setItems(
            new String[] {"现在不方便接听，稍后联系你。", "我正在忙，稍后回电。", "自定义回复"},
            (d, i) -> {
              if (i < 2)
                act(
                    () ->
                        LocalCallController.require(target)
                            .reject(true, i == 0 ? "现在不方便接听，稍后联系你。" : "我正在忙，稍后回电。"));
              else {
                EditText text =
                    LocalPhoneUI.input(this, "回复内容", android.text.InputType.TYPE_CLASS_TEXT);
                new AlertDialog.Builder(this)
                    .setTitle("拒接并回复")
                    .setView(text)
                    .setNegativeButton("取消", null)
                    .setPositiveButton(
                        "发送",
                        (dialog, w) -> {
                          String body = text.getText().toString();
                          if (SMSPayloadPolicy.validBody(body))
                            act(() -> LocalCallController.require(target).reject(true, body));
                        })
                    .show();
              }
            })
        .setNegativeButton("取消", null)
        .show();
  }

  @Override
  protected void onSaveInstanceState(Bundle state) {
    state.putString("call_id", callID);
    super.onSaveInstanceState(state);
  }

  private void chooseAccount() {
    if (accountDialog != null && accountDialog.isShowing()) return;
    var accounts = DefaultCallAccount.snapshot(this).accounts();
    if (accounts.isEmpty()) return;
    String[] labels = new String[accounts.size()];
    for (int i = 0; i < labels.length; i++) labels[i] = accounts.get(i).label();
    String target = callID;
    accountDialog =
        new AlertDialog.Builder(this)
            .setTitle("选择本次通话 SIM")
            .setItems(
                labels,
                (d, i) ->
                    act(
                        () ->
                            LocalCallController.require(target)
                                .phoneAccountSelected(accounts.get(i).handle(), false)))
            .setNegativeButton(
                "取消", (d, w) -> act(() -> LocalCallController.require(target).disconnect()))
            .create();
    accountDialog.show();
  }

  private void chooseAudio() {
    CallAudioState audio = AirSIMInCallService.localAudioState();
    if (audio == null) return;
    int[] routes = {
      CallAudioState.ROUTE_EARPIECE,
      CallAudioState.ROUTE_WIRED_HEADSET,
      CallAudioState.ROUTE_SPEAKER,
      CallAudioState.ROUTE_BLUETOOTH
    };
    String[] names = {"听筒", "有线耳机", "扬声器", "蓝牙"};
    List<Integer> values = new ArrayList<>();
    List<String> labels = new ArrayList<>();
    for (int i = 0; i < routes.length; i++)
      if ((audio.getSupportedRouteMask() & routes[i]) != 0) {
        values.add(routes[i]);
        labels.add(names[i]);
      }
    new AlertDialog.Builder(this)
        .setTitle("通话音频")
        .setItems(
            labels.toArray(new String[0]),
            (d, i) -> act(() -> AirSIMInCallService.localAudioRoute(values.get(i))))
        .show();
  }

  private void mergeCalls() {
    Call call = LocalCallController.require(callID);
    List<Call> others = call.getConferenceableCalls();
    List<String> labels = new ArrayList<>(), ids = new ArrayList<>();
    for (Call other : others) {
      String id = CallRepository.id(other);
      if (!id.isEmpty()) {
        ids.add(id);
        labels.add(CallRepository.number(id));
      }
    }
    if (ids.isEmpty()) return;
    new AlertDialog.Builder(this)
        .setTitle("合并通话")
        .setItems(
            labels.toArray(new String[0]),
            (d, i) -> act(() -> LocalCallController.merge(callID, ids.get(i))))
        .show();
  }

  @Override
  protected void onNewIntent(Intent intent) {
    super.onNewIntent(intent);
    setIntent(intent);
    String id = intent.getStringExtra(EXTRA_CALL_ID);
    if (id != null && !id.isEmpty()) callID = id;
    shownPeer = "";
    updateCall();
  }

  @Override
  protected void onResume() {
    super.onResume();
    handler.removeCallbacks(refresh);
    handler.post(refresh);
  }

  @Override
  protected void onPause() {
    handler.removeCallbacks(refresh);
    Call call = CallRepository.localCall(callID);
    if (call != null) act(call::stopDtmfTone);
    super.onPause();
  }

  private int dp(int value) {
    return LocalPhoneUI.dp(this, value);
  }
}
