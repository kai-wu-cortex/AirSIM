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
  private XiaomiSmsNotice xiaomiSms;
  private LinearLayout smsReadNotice;
  private final ContentObserver observer =
      new ContentObserver(handler) {
        @Override
        public void onChange(boolean self) {
          refresh();
        }
      };
  private volatile int generation;
  private boolean observing, closed;
  private TextView callState;
  private Object cachedRows;
  private String query = "";
  private boolean missedOnly;
  private Map<String, String> contactNames = Collections.emptyMap();
  private Map<Integer, String> slotLabels = Collections.emptyMap();
  private LinearLayout feedback;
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
    root.setPadding(dp(16), 0, dp(16), dp(16));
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
    LinearLayout heading = PhoneComponents.header(activity, "通话", null);
    heading.addView(PhoneComponents.action(activity, "contacts", "联系人",
        () -> activity.startActivity(new Intent(activity, LocalContactsActivity.class))));
    root.addView(heading);
    LinearLayout segments = LocalPhoneUI.row(activity);
    TextView keypad = tab("拨号盘"), recent = tab("最近通话");
    segments.addView(keypad, PhoneComponents.flex());
    segments.addView(recent, PhoneComponents.flex());
    root.addView(segments, LocalPhoneUI.top(activity, 4));
    PhoneComponents.divider(root);

    LinearLayout pad = LocalPhoneUI.column(activity);
    TextView sim = LocalPhoneUI.button(activity, DefaultCallAccount.selectedLabel(activity), false);
    sim.setBackground(LocalPhoneUI.ripple(activity, android.graphics.Color.TRANSPARENT, 24));
    sim.setTextColor(LocalPhoneUI.muted(activity));
    sim.setMaxLines(2);
    sim.setEllipsize(android.text.TextUtils.TruncateAt.END);
    sim.setCompoundDrawablesRelative(
        LocalPhoneUI.icon(activity, "sim", LocalPhoneUI.accent(activity), 19), null,
        LocalPhoneUI.icon(activity, "down", LocalPhoneUI.muted(activity), 18), null);
    sim.setCompoundDrawablePadding(dp(8));
    sim.setOnClickListener(v -> chooseSIM.run());
    LinearLayout.LayoutParams simParams = new LinearLayout.LayoutParams(-2, -2);
    simParams.gravity = Gravity.CENTER_HORIZONTAL;
    simParams.topMargin = dp(10);
    pad.addView(sim, simParams);

    LinearLayout display = LocalPhoneUI.row(activity);
    display.setMinimumHeight(dp(88));
    display.addView(new Space(activity), dp(48), 1);
    input.setGravity(Gravity.CENTER);
    input.setSingleLine(true);
    input.setPadding(0, dp(6), 0, dp(6));
    input.setTextDirection(View.TEXT_DIRECTION_LTR);
    input.setShowSoftInputOnFocus(false);
    input.setHint("输入号码");
    input.setTextColor(LocalPhoneUI.textColor(activity));
    input.setHintTextColor(LocalPhoneUI.muted(activity));
    input.setBackgroundColor(android.graphics.Color.TRANSPARENT);
    display.addView(input, PhoneComponents.flex());
    ImageButton delete = PhoneComponents.action(activity, "delete", "删除号码，长按清空", () -> {
      int start = Math.max(0, Math.min(input.getSelectionStart(), input.getSelectionEnd()));
      int end = Math.max(start, Math.max(input.getSelectionStart(), input.getSelectionEnd()));
      if (start != end) input.getText().delete(start, end);
      else if (start > 0) input.getText().delete(start - 1, start);
    });
    delete.setOnLongClickListener(v -> {
      input.setText("");
      return true;
    });
    display.addView(delete);
    Runnable sizeNumber = () -> {
      delete.setVisibility(input.length() == 0 ? View.INVISIBLE : View.VISIBLE);
      input.setTextSize(input.length() == 0 ? 23 : input.length() <= 9 ? 40 : input.length() <= 12 ? 32 : 25);
    };
    input.addTextChangedListener(new android.text.TextWatcher() {
      public void beforeTextChanged(CharSequence s, int a, int b, int count) {}
      public void onTextChanged(CharSequence s, int a, int b, int count) { sizeNumber.run(); }
      public void afterTextChanged(android.text.Editable e) {}
    });
    sizeNumber.run();
    pad.addView(display, new LinearLayout.LayoutParams(-1, -2, 1));
    String[] digits = {"1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"};
    String[] letters = {"", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ", "", "+", ""};
    for (int row = 0; row < 4; row++) {
      LinearLayout line = LocalPhoneUI.row(activity);
      for (int col = 0; col < 3; col++) {
        int index = row * 3 + col;
        String key = digits[index];
        TextView cell = LocalPhoneUI.button(activity, key, false);
        cell.setTextSize(30);
        cell.setContentDescription(key);
        cell.setMinHeight(dp(66));
        cell.setIncludeFontPadding(false);
        cell.setPadding(dp(4), dp(2), dp(4), dp(2));
        cell.setTypeface(android.graphics.Typeface.create("sans-serif", 0));
        cell.setTextColor(LocalPhoneUI.textColor(activity));
        cell.setBackground(LocalPhoneUI.ripple(activity, android.graphics.Color.TRANSPARENT, 32));
        android.text.SpannableString label =
            new android.text.SpannableString(
                key + "\n" + (letters[index].isEmpty() ? " " : letters[index]));
        label.setSpan(
            new android.text.style.AbsoluteSizeSpan(11, true), key.length() + 1, label.length(), 0);
        label.setSpan(new android.text.style.ForegroundColorSpan(LocalPhoneUI.muted(activity)),
            key.length() + 1, label.length(), 0);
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
    TextView call = LocalPhoneUI.button(activity, "", true);
    call.setMinHeight(dp(56));
    call.setTextSize(16);
    call.setBackground(LocalPhoneUI.ripple(activity, LocalPhoneUI.accent(activity), 28));
    dialButton = call;
    call.setOnClickListener(v -> submitDial());
    LinearLayout.LayoutParams callLayout = LocalPhoneUI.top(activity, 24);
    callLayout.setMarginStart(dp(26));
    callLayout.setMarginEnd(dp(26));
    pad.addView(call, callLayout);
    feedback = LocalPhoneUI.row(activity);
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
          if (!id.isEmpty())
            activity.startActivity(
                new Intent(activity, CallScreenActivity.class)
                    .putExtra(CallScreenActivity.EXTRA_CALL_ID, id));
        });
    pad.addView(callState, LocalPhoneUI.top(activity, 12));
    refreshCallState();
    root.addView(pad, new LinearLayout.LayoutParams(-1, -2, 1));
    LinearLayout recentContent = LocalPhoneUI.column(activity);
    EditText recentSearch = searchBox("搜索姓名或号码");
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
    LinearLayout filters = LocalPhoneUI.row(activity);
    filters.addView(filter, PhoneComponents.flex());
    filters.addView(PhoneComponents.action(activity, "settings", "默认电话应用设置", role));
    recentContent.addView(filters, LocalPhoneUI.top(activity, 8));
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
    return view;
  }

  private TextView tab(String title) {
    TextView item = new TextView(activity) {
      private final android.graphics.Paint paint = new android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG);
      @Override protected void onDraw(android.graphics.Canvas canvas) {
        super.onDraw(canvas);
        if (!isSelected()) return;
        paint.setColor(LocalPhoneUI.accent(activity));
        float center = getWidth() / 2f;
        canvas.drawRoundRect(center - dp(24), getHeight() - dp(3), center + dp(24),
            getHeight() + dp(3), dp(3), dp(3), paint);
      }
      @Override public CharSequence getAccessibilityClassName() { return Button.class.getName(); }
    };
    item.setText(title);
    item.setFocusable(true);
    item.setTextSize(15);
    item.setMinHeight(dp(48));
    item.setGravity(Gravity.CENTER);
    PhoneComponents.medium(item);
    item.setBackground(LocalPhoneUI.ripple(activity, android.graphics.Color.TRANSPARENT, 12));
    return item;
  }

  private void segment(TextView item, boolean selected) {
    item.setSelected(selected);
    item.setTextColor(selected ? LocalPhoneUI.accent(activity) : LocalPhoneUI.muted(activity));
  }

  private EditText searchBox(String hint) {
    EditText search = LocalPhoneUI.input(activity, hint, android.text.InputType.TYPE_CLASS_TEXT);
    search.setSingleLine(true);
    search.setMinHeight(dp(50));
    search.setPadding(dp(16), dp(10), dp(16), dp(10));
    search.setBackground(LocalPhoneUI.shape(activity, LocalPhoneUI.navigation(activity), 14));
    LocalPhoneUI.leadingIcon(search, "search", LocalPhoneUI.muted(activity));
    return search;
  }

  View messages() {
    LinearLayout heading = PhoneComponents.header(activity, "短信", null);
    ImageButton options = PhoneComponents.action(activity, "more", "短信选项", null);
    options.setOnClickListener(v -> {
      PopupMenu menu = new PopupMenu(activity, v);
      menu.getMenu().add(DefaultSMSRole.held(activity) ? "管理默认应用" : "设为默认短信应用")
          .setOnMenuItemClickListener(item -> {
            if (DefaultSMSRole.held(activity)) {
              try {
                activity.startActivity(new Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS));
              } catch (ActivityNotFoundException | SecurityException e) {
                Toast.makeText(activity, "请在系统设置中管理默认应用", Toast.LENGTH_SHORT).show();
              }
            } else DefaultSMSRole.request(activity);
            return true;
          });
      if (xiaomiSms.applicable())
        menu.getMenu().add("小米通知类短信权限").setOnMenuItemClickListener(item -> {
          xiaomiSms.openSettings();
          return true;
        });
      menu.getMenu().add("刷新本机短信").setOnMenuItemClickListener(item -> { refreshAccess(); return true; });
      menu.show();
    });
    heading.addView(options);
    root.addView(heading);
    EditText search = searchBox("搜索号码或短信");
    root.addView(search, LocalPhoneUI.top(activity, 7));
    search.addTextChangedListener(
        new android.text.TextWatcher() {
          public void beforeTextChanged(CharSequence s, int start, int count, int after) {}

          public void onTextChanged(CharSequence s, int start, int before, int count) {
            query = s.toString().trim().toLowerCase(java.util.Locale.ROOT);
            if (cachedRows != null) render(cachedRows);
          }

          public void afterTextChanged(android.text.Editable e) {}
        });
    xiaomiSms = new XiaomiSmsNotice(activity, this::refresh);
    root.addView(xiaomiSms, LocalPhoneUI.top(activity, 12));
    smsReadNotice = LocalPhoneUI.column(activity);
    smsReadNotice.setVisibility(View.GONE);
    root.addView(smsReadNotice, LocalPhoneUI.top(activity, 12));
    root.addView(list, LocalPhoneUI.top(activity, 12));
    root.setPadding(dp(16), 0, dp(16), dp(96));
    FrameLayout frame = new FrameLayout(activity);
    frame.addView(view, new FrameLayout.LayoutParams(-1, -1));
    TextView compose = LocalPhoneUI.button(activity, "写短信", false);
    LocalPhoneUI.leadingIcon(compose, "edit", LocalPhoneUI.onContainer(activity));
    compose.setMinHeight(dp(56));
    compose.setBackground(LocalPhoneUI.ripple(activity, LocalPhoneUI.container(activity), 16));
    compose.setOnClickListener(v -> openSMS(""));
    FrameLayout.LayoutParams fp =
        new FrameLayout.LayoutParams(-2, -2, Gravity.BOTTOM | Gravity.END);
    fp.setMargins(dp(16), dp(16), dp(16), dp(16));
    frame.addView(compose, fp);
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
    refreshAccess();
  }

  void refreshAccess() {
    if (xiaomiSms != null) xiaomiSms.refresh();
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
      callState.setVisibility(CallRepository.firstId().isEmpty() ? View.GONE : View.VISIBLE);
    if (dialObservation != null && dialCallID.isEmpty())
      dialCallID = dialObservation.matchingCallID();
    int state = dialCallID.isEmpty() ? -1 : CallRepository.state(dialCallID);
    if (!callScreenOpened
        && observing
        && !dialCallID.isEmpty()
        && state != -1
        && state != android.telecom.Call.STATE_DISCONNECTED) {
      callScreenOpened = true;
      activity.startActivity(
          new Intent(activity, CallScreenActivity.class)
              .putExtra(CallScreenActivity.EXTRA_CALL_ID, dialCallID));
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
    String title = dialFeedback.animating() ? "正在拨号…" : dialFeedback.busy() ? "通话中" : "拨打";
    if (!title.equals(dialButton.getContentDescription())) {
      android.text.SpannableString label = new android.text.SpannableString("\uFFFC  " + title);
      label.setSpan(new android.text.style.ImageSpan(
              LocalPhoneUI.icon(activity, "call", LocalPhoneUI.onAccent(activity), 21),
              android.text.style.DynamicDrawableSpan.ALIGN_CENTER), 0, 1, 0);
      dialButton.setText(label);
      dialButton.setContentDescription(title);
    }
    feedback.setVisibility(dialFeedback.label().isEmpty() && !dialFeedback.animating() ? View.GONE : View.VISIBLE);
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
    boolean canRead = activity.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED;
    if (!canRead) {
      clearHistory();
      list.removeAllViews();
      TextView grant = LocalPhoneUI.button(activity, sms ? "授权读取本机短信" : "授权读取通话记录", false);
      grant.setOnClickListener(
          v -> activity.requestPermissions(new String[] {permission}, READ_PERMISSION));
      if (!sms) {
        list.addView(grant);
        return;
      }
      smsReadNotice.removeAllViews();
      smsReadNotice.addView(grant);
      smsReadNotice.addView(
          LocalPhoneUI.text(activity, "仅显示 AirSIM 本地记录。授权读取不会改变默认短信应用。", 14, LocalPhoneUI.muted(activity)),
          LocalPhoneUI.top(activity, 8));
      smsReadNotice.setVisibility(View.VISIBLE);
    } else if (sms) {
      smsReadNotice.setVisibility(View.GONE);
    }
    READS.execute(
        () -> {
          if (token != generation) return;
          try {
            Object rows = sms
                ? (canRead ? LocalPhoneData.messages(activity) : new LocalPhoneStore(activity).localHistory())
                : LocalPhoneData.recents(activity);
            Map<String, String> names = new HashMap<>();
            Map<Integer, String> slots = new HashMap<>();
            if (sms) {
              for (var m : (List<LocalPhonePresentation.Message>) rows) {
                if (token != generation) return;
                if (!names.containsKey(m.address()))
                  names.put(m.address(), LocalContacts.name(activity, m.address()));
                // Only resolve the provider's actual sub ID, never the outgoing default.
                slots.computeIfAbsent(m.subscription(), id -> LocalSubscriptions.incoming(activity, id).slot());
              }
            }
            activity.runOnUiThread(
                () -> {
                  if (closed || token != generation || activity.isDestroyed()) return;
                  contactNames = names;
                  slotLabels = slots;
                  render(rows);
                });
          } catch (RuntimeException e) {
            var local = sms ? new LocalPhoneStore(activity).localHistory() : null;
            activity.runOnUiThread(
                () -> {
                  if (closed || token != generation || activity.isDestroyed()) return;
                  clearHistory();
                  LinearLayout notice = sms ? smsReadNotice : list;
                  notice.removeAllViews();
                  notice.setVisibility(View.VISIBLE);
                  notice.addView(
                      LocalPhoneUI.text(
                          activity, sms ? "暂时无法读取系统短信，仅显示 AirSIM 本地记录。" : "暂时无法读取，请检查系统权限后重试。",
                          15, LocalPhoneUI.muted(activity)));
                  TextView retry = LocalPhoneUI.button(activity, "重试", false);
                  retry.setOnClickListener(v -> refreshAccess());
                  notice.addView(retry);
                  if (sms) render(local);
                });
          }
        });
  }

  private void clearHistory() {
    cachedRows = null;
    contactNames = Collections.emptyMap();
    slotLabels = Collections.emptyMap();
  }

  @SuppressWarnings("unchecked")
  private void render(Object data) {
    cachedRows = data;
    int y = view.getScrollY();
    list.removeAllViews();
    if (sms) {
      List<LocalPhonePresentation.Message> all = (List<LocalPhonePresentation.Message>) data;
      long now = System.currentTimeMillis();
      Set<String> matches = new HashSet<>();
      for (var m : all)
        if ((m.address() + " " + contactNames.getOrDefault(m.address(), "") + " " + m.body()
                + " " + LocalPhonePresentation.simLabel(m, slotLabels))
            .toLowerCase(java.util.Locale.ROOT)
            .contains(query)) matches.add(LocalPhonePresentation.peer(m.address()));
      for (var row : LocalPhonePresentation.threads(all)) {
        if (!query.isEmpty() && !matches.contains(row.key())) continue;
        if (list.getChildCount() != 0) PhoneComponents.divider(list);
        LinearLayout cell = LocalPhoneUI.row(activity);
        cell.setMinimumHeight(dp(73));
        cell.setPaddingRelative(0, dp(11), 0, dp(11));
        cell.setBackground(LocalPhoneUI.ripple(activity, android.graphics.Color.TRANSPARENT, 12));
        cell.setFocusable(true);
        String name = contactNames.getOrDefault(row.address(), "");
        boolean named = name != null && !name.isBlank() && !name.equals(row.address());
        boolean unread = row.unread() > 0;
        if (named) {
          TextView initial = LocalPhoneUI.text(
              activity, name.substring(0, name.offsetByCodePoints(0, 1)), 16,
              unread ? LocalPhoneUI.onContainer(activity) : LocalPhoneUI.muted(activity));
          initial.setGravity(Gravity.CENTER);
          PhoneComponents.medium(initial);
          initial.setBackground(LocalPhoneUI.shape(activity,
              unread ? LocalPhoneUI.container(activity) : LocalPhoneUI.navigation(activity), 21));
          initial.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
          cell.addView(initial, dp(41), dp(41));
        } else {
          ImageView avatar = LocalPhoneUI.avatar(activity);
          if (!unread) {
            avatar.setBackground(LocalPhoneUI.shape(activity, LocalPhoneUI.navigation(activity), 21));
            avatar.setImageDrawable(LocalPhoneUI.icon(activity, "person", LocalPhoneUI.muted(activity), 22));
          }
          cell.addView(avatar, dp(41), dp(41));
        }
        LinearLayout copy = LocalPhoneUI.column(activity);
        LinearLayout.LayoutParams cp = PhoneComponents.flex();
        cp.setMarginStart(dp(13));
        cell.addView(copy, cp);
        LinearLayout line = LocalPhoneUI.row(activity);
        TextView peer = LocalPhoneUI.text(activity, named ? name : row.address(), 16, LocalPhoneUI.textColor(activity));
        PhoneComponents.compact(peer);
        if (unread) peer.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
        else PhoneComponents.medium(peer);
        LinearLayout identity = LocalPhoneUI.row(activity);
        // Shrink the sender first on narrow screens. Never push the SIM chip or time out of view.
        identity.addView(peer, new LinearLayout.LayoutParams(-2, -2, 1));
        String slot = LocalPhonePresentation.simLabel(row.latest(), slotLabels);
        if (!slot.isBlank()) {
          TextView badge = LocalPhoneUI.text(activity, slot, 12,
              "SIM 2".equals(slot) ? LocalPhoneUI.onContainer(activity) : LocalPhoneUI.muted(activity));
          PhoneComponents.medium(badge);
          badge.setPadding(dp(6), dp(2), dp(6), dp(2));
          badge.setBackground(LocalPhoneUI.shape(activity,
              "SIM 2".equals(slot) ? LocalPhoneUI.container(activity) : LocalPhoneUI.navigation(activity), 5));
          LinearLayout.LayoutParams chip = new LinearLayout.LayoutParams(-2, -2);
          chip.setMarginStart(dp(7));
          identity.addView(badge, chip);
        }
        LinearLayout sender = LocalPhoneUI.row(activity);
        sender.addView(identity, -2, -2);
        line.addView(sender, PhoneComponents.flex());
        TextView date = LocalPhoneUI.text(activity,
            LocalPhonePresentation.threadTime(row.latest().date(), now), 12,
            unread ? LocalPhoneUI.accent(activity) : LocalPhoneUI.muted(activity));
        date.setPaddingRelative(dp(6), 0, 0, 0);
        line.addView(date);
        if (unread) {
          PhoneComponents.medium(date);
          View dot = new View(activity);
          dot.setContentDescription(row.unread() + " 条未读");
          dot.setBackground(LocalPhoneUI.shape(activity, LocalPhoneUI.accent(activity), 5));
          LinearLayout.LayoutParams dotParams = new LinearLayout.LayoutParams(dp(8), dp(8));
          dotParams.setMarginStart(dp(7));
          line.addView(dot, dotParams);
        }
        copy.addView(line);
        TextView body = LocalPhoneUI.text(activity, row.latest().body().replace('\n', ' '), 14,
            unread ? LocalPhoneUI.textColor(activity) : LocalPhoneUI.muted(activity));
        PhoneComponents.compact(body);
        if (unread) PhoneComponents.medium(body);
        copy.addView(body, LocalPhoneUI.top(activity, 4));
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
        if (list.getChildCount() != 0) PhoneComponents.divider(list);
        LinearLayout cell = LocalPhoneUI.column(activity);
        cell.setMinimumHeight(dp(74));
        cell.setPaddingRelative(dp(2), dp(12), dp(2), dp(12));
        cell.setBackground(LocalPhoneUI.ripple(activity, android.graphics.Color.TRANSPARENT, 12));
        String label = row.name() == null || row.name().isEmpty() ? row.number() : row.name();
        TextView title =
            LocalPhoneUI.text(
                activity,
                label == null || label.isEmpty() ? "未知号码" : label,
                16,
                row.type() == 3 ? LocalPhoneUI.error(activity) : LocalPhoneUI.textColor(activity));
        LocalPhoneUI.leadingIcon(
            title,
            "call",
            row.type() == 3 ? LocalPhoneUI.error(activity) : LocalPhoneUI.muted(activity));
        PhoneComponents.medium(title);
        PhoneComponents.compact(title);
        cell.addView(title);
        String direction =
            switch (row.type()) {
              case 1 -> "呼入";
              case 2 -> "呼出";
              case 3 -> "未接来电";
              case 5 -> "已拒接";
              default -> "通话";
            };
        TextView detail =
            LocalPhoneUI.text(
                activity,
                direction
                    + " · "
                    + LocalPhonePresentation.time(row.date())
                    + " · "
                    + row.duration()
                    + " 秒",
                14,
                LocalPhoneUI.muted(activity));
        detail.setPaddingRelative(dp(32), 0, 0, 0);
        cell.addView(detail, LocalPhoneUI.top(activity, 4));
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
        list.addView(cell, -1, -2);
      }
    }
    if (list.getChildCount() == 0 && !(sms && smsReadNotice.getVisibility() == View.VISIBLE && query.isEmpty())) {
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
