package com.airsim.phonecontrol;

import android.Manifest;
import android.app.*;
import android.content.*;
import android.content.pm.PackageManager;
import android.database.ContentObserver;
import android.net.Uri;
import android.os.*;
import android.provider.*;
import android.view.*;
import android.widget.*;
import java.util.*;
import java.util.concurrent.*;

/** New local pages in MainActivity; existing host services and settings stay untouched. */
final class LocalPhonePanel {
  static final int READ_PERMISSION = 171;
  private static final ExecutorService READS = Executors.newSingleThreadExecutor();
  private final Activity activity;
  private final boolean sms;
  private final Handler handler = new Handler(Looper.getMainLooper());
  private final LinearLayout root, list;
  private final ScrollView view;
  private final ContentObserver observer =
      new ContentObserver(handler) {
        @Override
        public void onChange(boolean self) {
          refresh();
        }
      };
  private int generation;
  private boolean observing, closed;
  private TextView callState;
  private Object cachedRows;
  private String query = "";
  private boolean missedOnly;
  private volatile java.util.Map<String, String> contactNames = new java.util.HashMap<>();
  private final Runnable tick =
      new Runnable() {
        public void run() {
          if (!closed && observing) {
            refreshCallState();
            handler.postDelayed(this, 1000);
          }
        }
      };
  private EditText number;
  private java.util.function.BooleanSupplier dial;
  private final LocalDialFeedback dialFeedback = new LocalDialFeedback();
  private CallRepository.OutgoingCallObservation dialObservation;
  private String dialCallID = "";
  private boolean callScreenOpened;
  private TextView dialButton, dialStatus;
  private ProgressBar dialProgress;
  private Runnable showKeypad;

  LocalPhonePanel(Activity activity, boolean sms) {
    this.activity = activity;
    this.sms = sms;
    root = LocalPhoneUI.column(activity);
    root.setPadding(dp(18), dp(18), dp(18), dp(24));
    root.setBackgroundColor(LocalPhoneUI.bg(activity));
    list = LocalPhoneUI.column(activity);
    view = LocalPhoneUI.scroll(activity, root);
    list.addView(
        LocalPhoneUI.text(
            activity, sms ? "正在读取短信…" : "正在读取通话记录…", 14, LocalPhoneUI.muted(activity)),
        LocalPhoneUI.top(activity, 16));
  }

  View calls(
      EditText input, java.util.function.BooleanSupplier dial, Runnable chooseSIM, Runnable role) {
    this.number = input;
    this.dial = dial;
    LinearLayout heading = LocalPhoneUI.row(activity);
    heading.addView(LocalPhoneUI.title(activity, "电话"), new LinearLayout.LayoutParams(0, -2, 1));
    TextView options = LocalPhoneUI.iconButton(activity, "settings", "默认电话应用设置", false);
    options.setOnClickListener(v -> role.run());
    heading.addView(options, new LinearLayout.LayoutParams(dp(48), dp(48)));
    root.addView(heading);
    LinearLayout segments = LocalPhoneUI.row(activity);
    segments.setPadding(dp(4), dp(4), dp(4), dp(4));
    segments.setBackground(LocalPhoneUI.shape(activity, LocalPhoneUI.surface(activity), 28));
    TextView keypad = LocalPhoneUI.button(activity, "拨号盘", false),
        recent = LocalPhoneUI.button(activity, "最近通话", false);
    segments.addView(keypad, new LinearLayout.LayoutParams(0, -2, 1));
    segments.addView(recent, new LinearLayout.LayoutParams(0, -2, 1));
    root.addView(segments, LocalPhoneUI.top(activity, 20));
    LinearLayout pad = LocalPhoneUI.column(activity);
    TextView sim =
        LocalPhoneUI.button(activity, DefaultCallAccount.selectedLabel(activity) + "  ▾", false);
    LocalPhoneUI.leadingIcon(sim, "sim", LocalPhoneUI.onContainer(activity));
    sim.setOnClickListener(v -> chooseSIM.run());
    pad.addView(sim, LocalPhoneUI.top(activity, 20));
    input.setGravity(Gravity.CENTER);
    input.setTextSize(36);
    input.setShowSoftInputOnFocus(false);
    input.setHint("输入号码");
    input.setTextColor(LocalPhoneUI.textColor(activity));
    input.setHintTextColor(LocalPhoneUI.muted(activity));
    input.setBackgroundColor(android.graphics.Color.TRANSPARENT);
    input.setMinHeight(dp(88));
    pad.addView(input, LocalPhoneUI.top(activity, 8));
    String[] digits = {"1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"};
    String[] letters = {"", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ", "", "+", ""};
    for (int row = 0; row < 4; row++) {
      LinearLayout line = LocalPhoneUI.row(activity);
      for (int col = 0; col < 3; col++) {
        int index = row * 3 + col;
        String key = digits[index];
        TextView cell = LocalPhoneUI.button(activity, key, false);
        cell.setTextSize(32);
        cell.setContentDescription(key);
        cell.setMinHeight(dp(64));
        cell.setPadding(dp(4), dp(2), dp(4), dp(2));
        cell.setTypeface(android.graphics.Typeface.create("sans-serif", 0));
        cell.setTextColor(LocalPhoneUI.textColor(activity));
        cell.setBackground(LocalPhoneUI.ripple(activity, LocalPhoneUI.surface(activity), 32));
        android.text.SpannableString label =
            new android.text.SpannableString(
                key + "\n" + (letters[index].isEmpty() ? " " : letters[index]));
        label.setSpan(
            new android.text.style.AbsoluteSizeSpan(12, true), key.length() + 1, label.length(), 0);
        cell.setText(label);
        cell.setOnClickListener(
            v -> {
              v.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP);
              insert(key);
            });
        if (key.equals("0"))
          cell.setOnLongClickListener(
              v -> {
                insert("+");
                return true;
              });
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(0, -2, 1);
        p.setMargins(dp(4), 0, dp(4), 0);
        line.addView(cell, p);
      }
      pad.addView(line, LocalPhoneUI.top(activity, 8));
    }
    LinearLayout actions = LocalPhoneUI.row(activity);
    TextView call = LocalPhoneUI.button(activity, "拨打", true);
    LocalPhoneUI.leadingIcon(call, "call", LocalPhoneUI.onAccent(activity));
    call.setMinHeight(dp(64));
    call.setTextSize(18);
    dialButton = call;
    call.setOnClickListener(v -> submitDial());
    actions.addView(call, new LinearLayout.LayoutParams(0, -2, 1));
    TextView delete = LocalPhoneUI.iconButton(activity, "delete", "删除号码，长按清空", false);
    delete.setPadding(dp(20), dp(20), dp(20), dp(20));
    delete.setOnClickListener(
        v -> {
          int end = Math.max(0, input.getSelectionStart());
          if (end > 0) input.getText().delete(end - 1, end);
        });
    delete.setOnLongClickListener(
        v -> {
          input.setText("");
          return true;
        });
    LinearLayout.LayoutParams del = new LinearLayout.LayoutParams(dp(64), dp(64));
    del.setMarginStart(dp(12));
    actions.addView(delete, del);
    pad.addView(actions, LocalPhoneUI.top(activity, 20));
    LinearLayout feedback = LocalPhoneUI.row(activity);
    dialProgress = new ProgressBar(activity);
    dialProgress.setIndeterminate(true);
    dialProgress.setIndeterminateTintList(
        android.content.res.ColorStateList.valueOf(LocalPhoneUI.accent(activity)));
    feedback.addView(dialProgress, new LinearLayout.LayoutParams(dp(24), dp(24)));
    dialStatus = LocalPhoneUI.text(activity, "", 14, LocalPhoneUI.muted(activity));
    dialStatus.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
    LinearLayout.LayoutParams statusLayout = new LinearLayout.LayoutParams(0, -2, 1);
    statusLayout.setMarginStart(dp(12));
    feedback.addView(dialStatus, statusLayout);
    pad.addView(feedback, LocalPhoneUI.top(activity, 12));
    callState = LocalPhoneUI.button(activity, "返回当前通话", false);
    callState.setOnClickListener(
        v -> {
          String id = CallRepository.firstId();
          if (!id.isEmpty() && BackgroundCalls.defaultDialer(activity))
            activity.startActivity(
                new Intent(activity, CallScreenActivity.class)
                    .putExtra(CallScreenActivity.EXTRA_CALL_ID, id));
        });
    pad.addView(callState, LocalPhoneUI.top(activity, 12));
    refreshCallState();
    TextView contacts = LocalPhoneUI.button(activity, "联系人", false);
    contacts.setOnClickListener(
        v -> activity.startActivity(new Intent(activity, LocalContactsActivity.class)));
    pad.addView(contacts, LocalPhoneUI.top(activity, 12));
    root.addView(pad);
    LinearLayout recentContent = LocalPhoneUI.column(activity);
    EditText recentSearch =
        LocalPhoneUI.input(activity, "搜索姓名或号码", android.text.InputType.TYPE_CLASS_TEXT);
    recentContent.addView(recentSearch);
    recentSearch.addTextChangedListener(
        new android.text.TextWatcher() {
          public void beforeTextChanged(CharSequence s, int a, int b, int c) {}

          public void onTextChanged(CharSequence s, int a, int b, int c) {
            query = s.toString().trim().toLowerCase(java.util.Locale.ROOT);
            if (cachedRows != null) render(cachedRows);
          }

          public void afterTextChanged(android.text.Editable e) {}
        });
    TextView filter = LocalPhoneUI.button(activity, "全部通话 ▾", false);
    filter.setOnClickListener(
        v -> {
          missedOnly = !missedOnly;
          filter.setText(missedOnly ? "仅未接来电 ▾" : "全部通话 ▾");
          if (cachedRows != null) render(cachedRows);
        });
    recentContent.addView(filter, LocalPhoneUI.top(activity, 8));
    recentContent.addView(list, LocalPhoneUI.top(activity, 8));
    root.addView(recentContent, LocalPhoneUI.top(activity, 16));
    recentContent.setVisibility(View.GONE);
    Runnable selectPad =
        () -> {
          pad.setVisibility(View.VISIBLE);
          recentContent.setVisibility(View.GONE);
          segment(keypad, true);
          segment(recent, false);
        };
    showKeypad = selectPad;
    keypad.setOnClickListener(v -> selectPad.run());
    recent.setOnClickListener(
        v -> {
          pad.setVisibility(View.GONE);
          recentContent.setVisibility(View.VISIBLE);
          segment(keypad, false);
          segment(recent, true);
        });
    selectPad.run();
    refresh();
    return view;
  }

  private void segment(TextView item, boolean selected) {
    item.setSelected(selected);
    item.setTextColor(selected ? LocalPhoneUI.onContainer(activity) : LocalPhoneUI.muted(activity));
    item.setBackground(
        LocalPhoneUI.ripple(
            activity,
            selected ? LocalPhoneUI.container(activity) : android.graphics.Color.TRANSPARENT,
            24));
  }

  View messages() {
    root.addView(LocalPhoneUI.title(activity, "短信"));
    boolean background = BackgroundCalls.enabled(activity);
    TextView role =
        LocalPhoneUI.button(
            activity, background ? "后台模式 · 管理系统默认应用"
                : DefaultSMSRole.held(activity) ? "已是默认短信应用 · 管理默认应用" : "设为默认短信应用", false);
    role.setOnClickListener(
        v -> {
          if (background || DefaultSMSRole.held(activity))
            activity.startActivity(new Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS));
          else DefaultSMSRole.request(activity);
        });
    root.addView(role, LocalPhoneUI.top(activity, 12));
    EditText search =
        LocalPhoneUI.input(activity, "搜索号码或短信", android.text.InputType.TYPE_CLASS_TEXT);
    search.setSingleLine(true);
    LocalPhoneUI.leadingIcon(search, "search", LocalPhoneUI.muted(activity));
    root.addView(search, LocalPhoneUI.top(activity, 20));
    search.addTextChangedListener(
        new android.text.TextWatcher() {
          public void beforeTextChanged(CharSequence s, int start, int count, int after) {}

          public void onTextChanged(CharSequence s, int start, int before, int count) {
            query = s.toString().trim().toLowerCase(java.util.Locale.ROOT);
            if (cachedRows != null) render(cachedRows);
          }

          public void afterTextChanged(android.text.Editable e) {}
        });
    root.addView(
        LocalPhoneUI.text(activity, "本机短信 · 最近 500 条", 12, LocalPhoneUI.muted(activity)),
        LocalPhoneUI.top(activity, 16));
    root.addView(list, LocalPhoneUI.top(activity, 12));
    root.setPadding(dp(16), dp(20), dp(16), dp(100));
    FrameLayout frame = new FrameLayout(activity);
    frame.addView(view, new FrameLayout.LayoutParams(-1, -1));
    TextView compose = LocalPhoneUI.button(activity, "写短信", true);
    LocalPhoneUI.leadingIcon(compose, "edit", LocalPhoneUI.onAccent(activity));
    compose.setMinHeight(dp(56));
    compose.setBackground(LocalPhoneUI.ripple(activity, LocalPhoneUI.accent(activity), 16));
    compose.setElevation(dp(3));
    compose.setOnClickListener(v -> openSMS(""));
    FrameLayout.LayoutParams fp =
        new FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM | Gravity.END);
    fp.setMargins(dp(16), dp(16), dp(16), dp(16));
    frame.addView(compose, fp);
    refresh();
    return frame;
  }

  private void insert(String s) {
    int start = Math.max(0, number.getSelectionStart()),
        end = Math.max(start, number.getSelectionEnd());
    number.getText().replace(start, end, s);
  }

  void resume() {
    if (closed) return;
    if (!observing) {
      try {
        activity
            .getContentResolver()
            .registerContentObserver(
                sms ? Uri.parse("content://mms-sms") : CallLog.Calls.CONTENT_URI, true, observer);
      } catch (RuntimeException ignored) {
      }
      observing = true;
    }
    handler.removeCallbacks(tick);
    handler.post(tick);
    refresh();
  }

  void pause() {
    if (observing) {
      activity.getContentResolver().unregisterContentObserver(observer);
      observing = false;
    }
    handler.removeCallbacks(tick);
    if (dialProgress != null) dialProgress.setVisibility(View.GONE);
    generation++;
  }

  void close() {
    pause();
    closed = true;
    if (dialObservation != null) {
      dialObservation.close();
      dialObservation = null;
    }
  }

  private void submitDial() {
    if (!dialFeedback.begin(SystemClock.elapsedRealtime())) return;
    if (dialObservation != null) dialObservation.close();
    dialCallID = "";
    callScreenOpened = false;
    dialObservation = CallRepository.observeOutgoing(number.getText().toString().trim());
    if (showKeypad != null) showKeypad.run();
    renderDialFeedback();
    if (!dial.getAsBoolean()) {
      dialFeedback.rejected();
      dialObservation.close();
      dialObservation = null;
    }
    refreshCallState();
  }

  private void refreshCallState() {
    if (callState != null)
      callState.setVisibility(!CallRepository.firstId().isEmpty() && BackgroundCalls.defaultDialer(activity)
          ? View.VISIBLE : View.GONE);
    if (dialObservation != null && dialCallID.isEmpty())
      dialCallID = dialObservation.matchingCallID();
    int state = dialCallID.isEmpty() ? -1 : CallRepository.state(dialCallID);
    if (!callScreenOpened
        && observing
        && !dialCallID.isEmpty()
        && state != -1
        && state != android.telecom.Call.STATE_DISCONNECTED) {
      callScreenOpened = true;
      if (BackgroundCalls.defaultDialer(activity)) {
        activity.startActivity(
            new Intent(activity, CallScreenActivity.class)
                .putExtra(CallScreenActivity.EXTRA_CALL_ID, dialCallID));
      }
    }
    dialFeedback.update(
        SystemClock.elapsedRealtime(), state != -1, TelecomStateMapper.toWireState(state));
    if (!dialFeedback.busy() && dialObservation != null) {
      dialObservation.close();
      dialObservation = null;
    }
    renderDialFeedback();
  }

  private void renderDialFeedback() {
    if (dialButton == null) return;
    dialButton.setEnabled(!dialFeedback.busy());
    dialButton.setText(dialFeedback.animating() ? "正在拨号…" : dialFeedback.busy() ? "通话中" : "拨打");
    dialButton.setAlpha(dialFeedback.busy() ? 0.7f : 1f);
    if (dialStatus != null && !dialFeedback.label().contentEquals(dialStatus.getText()))
      dialStatus.setText(dialFeedback.label());
    if (dialProgress != null)
      dialProgress.setVisibility(dialFeedback.animating() && observing ? View.VISIBLE : View.GONE);
  }

  void refresh() {
    if (closed) return;
    int token = ++generation;
    String permission = sms ? Manifest.permission.READ_SMS : Manifest.permission.READ_CALL_LOG;
    if (activity.checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED) {
      list.removeAllViews();
      TextView grant = LocalPhoneUI.button(activity, sms ? "授权读取本机短信" : "授权读取通话记录", false);
      grant.setOnClickListener(
          v -> activity.requestPermissions(new String[] {permission}, READ_PERMISSION));
      list.addView(grant);
      if (sms)
        list.addView(
            LocalPhoneUI.text(activity, "可先写短信；读取授权不会改变默认短信应用。", 14, LocalPhoneUI.muted(activity)),
            LocalPhoneUI.top(activity, 8));
      return;
    }
    READS.execute(
        () -> {
          try {
            Object rows =
                sms ? LocalPhoneData.messages(activity) : LocalPhoneData.recents(activity);
            if (sms) {
              Map<String, String> names = new HashMap<>();
              for (var m : (List<LocalPhonePresentation.Message>) rows)
                if (!names.containsKey(m.address()))
                  names.put(m.address(), LocalContacts.name(activity, m.address()));
              contactNames = names;
            }
            activity.runOnUiThread(
                () -> {
                  if (closed || token != generation || activity.isDestroyed()) return;
                  render(rows);
                });
          } catch (RuntimeException e) {
            activity.runOnUiThread(
                () -> {
                  if (closed || token != generation) return;
                  list.removeAllViews();
                  list.addView(
                      LocalPhoneUI.text(
                          activity, "暂时无法读取，请检查系统权限后重试。", 15, LocalPhoneUI.muted(activity)));
                  TextView retry = LocalPhoneUI.button(activity, "重试", false);
                  retry.setOnClickListener(v -> refresh());
                  list.addView(retry);
                });
          }
        });
  }

  @SuppressWarnings("unchecked")
  private void render(Object data) {
    cachedRows = data;
    int y = view.getScrollY();
    list.removeAllViews();
    if (sms) {
      List<LocalPhonePresentation.Message> all = (List<LocalPhonePresentation.Message>) data;
      Set<String> matches = new HashSet<>();
      for (var m : all)
        if ((m.address() + " " + contactNames.getOrDefault(m.address(), "") + " " + m.body())
            .toLowerCase(java.util.Locale.ROOT)
            .contains(query)) matches.add(LocalPhonePresentation.peer(m.address()));
      for (var row : LocalPhonePresentation.threads(all)) {
        if (!query.isEmpty() && !matches.contains(row.key())) continue;
        LinearLayout cell = LocalPhoneUI.row(activity);
        cell.setGravity(Gravity.TOP);
        cell.setPadding(dp(12), dp(16), dp(12), dp(16));
        cell.setBackground(LocalPhoneUI.ripple(activity, android.graphics.Color.TRANSPARENT, 20));
        cell.setFocusable(true);
        cell.addView(LocalPhoneUI.avatar(activity), new LinearLayout.LayoutParams(dp(44), dp(44)));
        LinearLayout copy = LocalPhoneUI.column(activity);
        LinearLayout.LayoutParams cp = new LinearLayout.LayoutParams(0, -2, 1);
        cp.setMarginStart(dp(16));
        cell.addView(copy, cp);
        LinearLayout line = LocalPhoneUI.row(activity);
        TextView peer =
            LocalPhoneUI.text(
                activity,
                contactNames.getOrDefault(row.address(), row.address()),
                16,
                LocalPhoneUI.textColor(activity));
        peer.setSingleLine(true);
        peer.setEllipsize(android.text.TextUtils.TruncateAt.END);
        peer.setTypeface(
            android.graphics.Typeface.create(
                row.unread() > 0 ? "sans-serif-medium" : "sans-serif", 0));
        line.addView(peer, new LinearLayout.LayoutParams(0, -2, 1));
        TextView date =
            LocalPhoneUI.text(
                activity,
                LocalPhonePresentation.time(row.latest().date()),
                12,
                row.unread() > 0 ? LocalPhoneUI.accent(activity) : LocalPhoneUI.muted(activity));
        LinearLayout.LayoutParams dateP = new LinearLayout.LayoutParams(-2, -2);
        dateP.setMarginStart(dp(8));
        line.addView(date, dateP);
        copy.addView(line);
        TextView body =
            LocalPhoneUI.text(activity, row.latest().body(), 14, LocalPhoneUI.muted(activity));
        body.setMaxLines(2);
        body.setEllipsize(android.text.TextUtils.TruncateAt.END);
        copy.addView(body, LocalPhoneUI.top(activity, 4));
        if (row.unread() > 0) {
          TextView badge =
              LocalPhoneUI.text(activity, row.unread() + " 条未读", 12, LocalPhoneUI.accent(activity));
          copy.addView(badge, LocalPhoneUI.top(activity, 4));
        }
        cell.setOnClickListener(v -> openSMS(row.address()));
        list.addView(cell, new LinearLayout.LayoutParams(-1, -2));
      }
    } else {
      for (var row : (List<LocalPhoneData.Recent>) data) {
        if (missedOnly && row.type() != 3) continue;
        if (!query.isEmpty()
            && !(row.number() + " " + row.name())
                .toLowerCase(java.util.Locale.ROOT)
                .contains(query)) continue;
        LinearLayout cell = LocalPhoneUI.card(activity);
        String label = row.name() == null || row.name().isEmpty() ? row.number() : row.name();
        TextView title =
            LocalPhoneUI.text(
                activity,
                label == null || label.isEmpty() ? "未知号码" : label,
                18,
                row.type() == 3 ? LocalPhoneUI.error(activity) : LocalPhoneUI.textColor(activity));
        LocalPhoneUI.leadingIcon(
            title,
            "call",
            row.type() == 3 ? LocalPhoneUI.error(activity) : LocalPhoneUI.muted(activity));
        cell.addView(title);
        String direction =
            switch (row.type()) {
              case 1 -> "呼入";
              case 2 -> "呼出";
              case 3 -> "未接来电";
              case 5 -> "已拒接";
              default -> "通话";
            };
        cell.addView(
            LocalPhoneUI.text(
                activity,
                direction
                    + " · "
                    + LocalPhonePresentation.time(row.date())
                    + " · "
                    + row.duration()
                    + " 秒",
                14,
                LocalPhoneUI.muted(activity)),
            LocalPhoneUI.top(activity, 6));
        cell.setFocusable(true);
        cell.setOnClickListener(
            v -> {
              String value = row.number();
              if (value == null || SMSPayloadPolicy.normalizeDestination(value).isEmpty()) return;
              new AlertDialog.Builder(activity)
                  .setTitle(value)
                  .setItems(
                      new String[] {"拨打", "发送短信", "复制号码", "添加到联系人", "删除这条通话记录", "屏蔽／取消屏蔽号码"},
                      (d, i) -> {
                        if (i == 0) {
                          number.setText(value);
                          number.setSelection(value.length());
                          submitDial();
                        } else if (i == 1) openSMS(value);
                        else if (i == 2)
                          activity
                              .getSystemService(ClipboardManager.class)
                              .setPrimaryClip(ClipData.newPlainText("号码", value));
                        else if (i == 3) activity.startActivity(LocalContacts.save(value));
                        else if (i == 4) deleteRecent(row);
                        else block(value);
                      })
                  .show();
            });
        list.addView(cell, LocalPhoneUI.top(activity, 8));
      }
    }
    if (list.getChildCount() == 0) {
      LinearLayout empty = LocalPhoneUI.card(activity);
      empty.setGravity(Gravity.CENTER);
      empty.setPadding(dp(24), dp(40), dp(24), dp(40));
      TextView title =
          LocalPhoneUI.text(
              activity,
              sms ? (query.isEmpty() ? "暂无短信" : "没有找到短信") : "暂无通话记录",
              20,
              LocalPhoneUI.textColor(activity));
      empty.addView(title);
      TextView help =
          LocalPhoneUI.text(
              activity,
              sms ? (query.isEmpty() ? "收到的短信会显示在这里" : "试试其他号码或关键词") : "拨出或接听后，可在这里查看",
              14,
              LocalPhoneUI.muted(activity));
      help.setGravity(Gravity.CENTER);
      empty.addView(help, LocalPhoneUI.top(activity, 8));
      list.addView(empty, LocalPhoneUI.top(activity, 16));
    }
    view.post(() -> view.scrollTo(0, y));
  }

  private void deleteRecent(LocalPhoneData.Recent row) {
    new AlertDialog.Builder(activity)
        .setTitle("删除这条通话记录？")
        .setNegativeButton("取消", null)
        .setPositiveButton(
            "删除",
            (d, w) -> {
              if (activity.checkSelfPermission(Manifest.permission.WRITE_CALL_LOG)
                  != PackageManager.PERMISSION_GRANTED) {
                activity.requestPermissions(
                    new String[] {Manifest.permission.WRITE_CALL_LOG}, READ_PERMISSION);
                return;
              }
              READS.execute(
                  () -> {
                    try {
                      activity
                          .getContentResolver()
                          .delete(
                              ContentUris.withAppendedId(CallLog.Calls.CONTENT_URI, row.id()),
                              null,
                              null);
                      activity.runOnUiThread(this::refresh);
                    } catch (RuntimeException e) {
                      activity.runOnUiThread(
                          () ->
                              Toast.makeText(activity, "无法删除，请检查默认电话应用和权限", Toast.LENGTH_LONG)
                                  .show());
                    }
                  });
            })
        .show();
  }

  private void block(String value) {
    if (!BlockedNumberContract.canCurrentUserBlockNumbers(activity)) {
      Toast.makeText(activity, "请先设为默认电话应用后管理屏蔽号码", Toast.LENGTH_LONG).show();
      return;
    }
    boolean blocked = BlockedNumberContract.isBlocked(activity, value);
    new AlertDialog.Builder(activity)
        .setTitle(blocked ? "取消屏蔽此号码？" : "屏蔽此号码？")
        .setMessage("使用系统屏蔽列表；系统紧急通话规则仍然生效。")
        .setNegativeButton("取消", null)
        .setPositiveButton(
            "确定",
            (d, w) -> {
              try {
                if (blocked) BlockedNumberContract.unblock(activity, value);
                else {
                  ContentValues v = new ContentValues();
                  v.put(BlockedNumberContract.BlockedNumbers.COLUMN_ORIGINAL_NUMBER, value);
                  activity
                      .getContentResolver()
                      .insert(BlockedNumberContract.BlockedNumbers.CONTENT_URI, v);
                }
              } catch (RuntimeException e) {
                Toast.makeText(activity, "系统暂未允许修改屏蔽列表", Toast.LENGTH_LONG).show();
              }
            })
        .show();
  }

  private void openSMS(String address) {
    activity.startActivity(
        new Intent(activity, LocalSMSActivity.class).putExtra("address", address));
  }

  private int dp(int n) {
    return LocalPhoneUI.dp(activity, n);
  }
}
