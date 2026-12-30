package com.airsim.phonecontrol;

import android.Manifest;
import android.app.*;
import android.content.*;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.*;
import android.telephony.SubscriptionManager;
import android.text.InputType;
import android.view.*;
import android.widget.*;
import java.util.*;
import java.util.concurrent.*;

/** Local SMS conversation within the existing Standalone app. */
public final class LocalSMSActivity extends Activity {
  private static final ExecutorService READS = Executors.newSingleThreadExecutor();
  private static final ExecutorService SENDS = Executors.newSingleThreadExecutor();
  private final Handler handler = new Handler(Looper.getMainLooper());
  private final Runnable poll =
      new Runnable() {
        public void run() {
          if (resumed) {
            refresh();
            handler.postDelayed(this, 2500);
          }
        }
      };
  private EditText address, body;
  private TextView send, sim, notice, title;
  private LinearLayout messages;
  private ScrollView scroll;
  private LocalPhoneStore store;
  private String peer = "",
      simKey = "",
      simTitle = "系统默认短信卡",
      signature = "",
      pendingID = "",
      pendingBody = "";
  private volatile boolean resumed;
  private boolean loading, sending;
  private Uri attachment;
  private TextView counter;
  private volatile int generation;

  @Override
  protected void onCreate(Bundle state) {
    LocalPhoneUI.theme(this);
    super.onCreate(state);
    if (!RuntimeMode.isStandalone(this)) {
      finish();
      return;
    }
    store = new LocalPhoneStore(this);
    peer = state == null ? getIntent().getStringExtra("address") : state.getString("peer", "");
    if (peer == null) peer = "";
    if (state == null && getIntent().getData() != null) {
      Uri data = getIntent().getData();
      if (new java.util.HashSet<>(java.util.Arrays.asList("sms", "smsto", "mms", "mmsto"))
          .contains(data.getScheme())) {
        String part = data.getSchemeSpecificPart();
        peer = part == null ? "" : part.split("\\?", 2)[0];
      }
    }
    String initial = getIntent().getStringExtra("sms_body");
    if (initial == null) initial = "";
    if (state != null && state.getString("attachment") != null)
      attachment = Uri.parse(state.getString("attachment"));
    if (state != null) {
      simKey = state.getString("sim", "");
      simTitle = state.getString("sim_title", simTitle);
      pendingID = state.getString("pending", "");
      pendingBody = state.getString("pending_body", "");
    }
    LinearLayout root = LocalPhoneUI.column(this);
    root.setBackgroundColor(LocalPhoneUI.bg(this));
    LocalPhoneUI.insets(this, root);
    LinearLayout header = LocalPhoneUI.row(this);
    header.setPadding(dp(8), dp(8), dp(16), dp(8));
    TextView back = LocalPhoneUI.iconButton(this, "back", "返回短信列表", false);
    back.setBackground(LocalPhoneUI.ripple(this, android.graphics.Color.TRANSPARENT, 24));
    back.setOnClickListener(v -> finish());
    header.addView(back, new LinearLayout.LayoutParams(dp(48), dp(48)));
    header.addView(LocalPhoneUI.avatar(this), new LinearLayout.LayoutParams(dp(40), dp(40)));
    LinearLayout identity = LocalPhoneUI.column(this);
    title =
        LocalPhoneUI.text(
            this,
            peer.isEmpty() ? "新短信" : LocalContacts.name(this, peer),
            20,
            LocalPhoneUI.textColor(this));
    title.setMaxLines(2);
    title.setTypeface(android.graphics.Typeface.create("sans-serif-medium", 0));
    identity.addView(title);
    identity.addView(LocalPhoneUI.text(this, "短信", 12, LocalPhoneUI.muted(this)));
    LinearLayout.LayoutParams tp = new LinearLayout.LayoutParams(0, -2, 1);
    tp.setMarginStart(dp(12));
    header.addView(identity, tp);
    TextView more = LocalPhoneUI.button(this, "⋮", false);
    more.setContentDescription("会话选项");
    boolean background = BackgroundCalls.enabled(this);
    more.setOnClickListener(
        v ->
            new AlertDialog.Builder(this)
                .setItems(
                    background ? new String[] {"添加到联系人"}
                        : new String[] {"添加到联系人", "设为默认短信应用", "删除此会话"},
                    (d, i) -> {
                      if (i == 0)
                        startActivity(
                            LocalContacts.save(
                                peer.isEmpty() ? address.getText().toString() : peer));
                      else if (i == 1) DefaultSMSRole.request(this);
                      else deleteThread();
                    })
                .show());
    header.addView(more);
    root.addView(header);
    address =
        LocalPhoneUI.input(
            this, "收件人号码", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS);
    address.setId(17101);
    address.setSingleLine(true);
    address.setText(state == null ? peer : state.getString("address", peer));
    address.setEnabled(peer.isEmpty());
    address.setVisibility(peer.isEmpty() ? View.VISIBLE : View.GONE);
    LinearLayout.LayoutParams ap = LocalPhoneUI.top(this, 12);
    ap.setMargins(dp(16), dp(12), dp(16), 0);
    root.addView(address, ap);
    notice = LocalPhoneUI.text(this, "", 12, LocalPhoneUI.muted(this));
    notice.setPadding(dp(20), dp(4), dp(20), dp(4));
    root.addView(notice);
    messages = LocalPhoneUI.column(this);
    messages.setPadding(dp(16), dp(8), dp(16), dp(20));
    scroll = LocalPhoneUI.scroll(this, messages);
    root.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));
    LinearLayout controls = LocalPhoneUI.column(this);
    controls.setPadding(dp(16), 0, dp(16), dp(12));
    sim = LocalPhoneUI.button(this, simTitle + "  ▾", false);
    sim.setTextSize(12);
    sim.setBackground(LocalPhoneUI.ripple(this, android.graphics.Color.TRANSPARENT, 24));
    sim.setGravity(Gravity.START | Gravity.CENTER_VERTICAL);
    sim.setPadding(dp(4), dp(8), dp(4), dp(8));
    LocalPhoneUI.leadingIcon(sim, "sim", LocalPhoneUI.muted(this));
    sim.setTextColor(LocalPhoneUI.muted(this));
    sim.setOnClickListener(v -> chooseSIM());
    controls.addView(sim, new LinearLayout.LayoutParams(-1, -2));
    LinearLayout composer = LocalPhoneUI.row(this);
    composer.setGravity(Gravity.BOTTOM);
    body =
        LocalPhoneUI.input(
            this,
            "短信",
            InputType.TYPE_CLASS_TEXT
                | InputType.TYPE_TEXT_FLAG_MULTI_LINE
                | InputType.TYPE_TEXT_FLAG_CAP_SENTENCES);
    body.setId(17102);
    body.setMinLines(1);
    body.setMaxLines(5);
    body.setText(
        state == null
            ? (initial.isEmpty() ? store.draft(peer) : initial)
            : state.getString("body", ""));
    composer.addView(body, new LinearLayout.LayoutParams(0, -2, 1));
    send = LocalPhoneUI.button(this, "发送", true);
    send.setMinHeight(dp(56));
    send.setOnClickListener(v -> send());
    LinearLayout.LayoutParams sp = new LinearLayout.LayoutParams(-2, -2);
    sp.setMarginStart(dp(8));
    composer.addView(send, sp);
    controls.addView(composer);
    LinearLayout tools = LocalPhoneUI.row(this);
    TextView contact = LocalPhoneUI.button(this, "联系人", false);
    contact.setOnClickListener(
        v ->
            startActivityForResult(
                new Intent(this, LocalContactsActivity.class).putExtra("pick", true), 178));
    tools.addView(contact, new LinearLayout.LayoutParams(0, -2, 1));
    TextView attach = LocalPhoneUI.button(this, "添加附件", false);
    attach.setOnClickListener(
        v ->
            new AlertDialog.Builder(this)
                .setItems(
                    new String[] {"图片", "音频", "视频", "移除附件"},
                    (d, i) -> {
                      if (i == 3) {
                        attachment = null;
                        updateCounter();
                        return;
                      }
                      if (!DefaultSMSRole.held(this)) {
                        DefaultSMSRole.request(this);
                        return;
                      }
                      startActivityForResult(
                          new Intent(Intent.ACTION_OPEN_DOCUMENT)
                              .setType(new String[] {"image/*", "audio/*", "video/*"}[i])
                              .addCategory(Intent.CATEGORY_OPENABLE)
                              .addFlags(
                                  Intent.FLAG_GRANT_READ_URI_PERMISSION
                                      | Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION),
                          179);
                    })
                .show());
    tools.addView(attach, new LinearLayout.LayoutParams(0, -2, 1));
    controls.addView(tools);
    counter = LocalPhoneUI.text(this, "", 12, LocalPhoneUI.muted(this));
    controls.addView(counter);
    body.addTextChangedListener(
        new android.text.TextWatcher() {
          public void beforeTextChanged(CharSequence x, int a, int b, int c) {}

          public void onTextChanged(CharSequence x, int a, int b, int c) {
            updateCounter();
          }

          public void afterTextChanged(android.text.Editable e) {}
        });
    updateCounter();
    root.addView(controls);
    setContentView(root);
    if (checkSelfPermission(Manifest.permission.READ_SMS) != PackageManager.PERMISSION_GRANTED)
      notice.setText("未授权读取短信，可在短信首页授权。");
  }

  private void chooseSIM() {
    DefaultCallAccount.Snapshot snapshot = DefaultCallAccount.snapshot(this);
    List<DefaultCallAccount.Account> accounts = new ArrayList<>();
    for (var a : snapshot.accounts()) if (DefaultCallAccount.validSubscription(a.subscriptionId())) accounts.add(a);
    String[] choices = new String[accounts.size() + 1];
    choices[0] = "系统默认短信卡";
    int selected = simKey.isEmpty() ? 0 : -1;
    for (int i = 0; i < accounts.size(); i++) {
      var a = accounts.get(i);
      choices[i + 1] = a.label() + (a.number().isEmpty() ? "" : " · " + a.number());
      if (a.key().equals(simKey)) selected = i + 1;
    }
    new AlertDialog.Builder(this)
        .setTitle("本次短信使用的 SIM")
        .setSingleChoiceItems(
            choices,
            selected,
            (d, index) -> {
              simKey = index == 0 ? "" : accounts.get(index - 1).key();
              simTitle = choices[index];
              sim.setText(simTitle + "  ▾");
              d.dismiss();
            })
        .setNegativeButton("取消", null)
        .show();
  }

  private void send() {
    if (sending) return;
    List<String> recipients;
    try {
      recipients =
          LocalMessagingPolicy.recipients(peer.isEmpty() ? address.getText().toString() : peer);
    } catch (Exception e) {
      error(e.getMessage());
      return;
    }
    String recipient = String.join(";", recipients);
    String content = body.getText().toString();
    if (DefaultSMSRole.held(this)) {
      sendNative(recipients, content);
      return;
    }
    if (recipients.size() > 1 || attachment != null) {
      error("群发彩信或附件需要先设为默认短信应用");
      return;
    }
    if (recipient.isEmpty() || !SMSPayloadPolicy.validBody(content)) {
      error("请输入有效号码和短信内容（最多 2000 字符）");
      return;
    }
    if (checkSelfPermission(Manifest.permission.SEND_SMS) != PackageManager.PERMISSION_GRANTED) {
      requestPermissions(new String[] {Manifest.permission.SEND_SMS}, 172);
      return;
    }
    final String selected = simKey;
    final String id;
    try {
      int sub =
          selected.isEmpty()
              ? -1
              : DefaultCallAccount.smsSubscription(DefaultCallAccount.snapshot(this), selected);
      id = store.reserve(recipient, content, selected, sub, System.currentTimeMillis());
    } catch (Exception e) {
      error(e.getMessage());
      return;
    }
    pendingID = id;
    pendingBody = content;
    sending = true;
    send.setEnabled(false);
    send.setText("发送中");
    sim.setEnabled(false);
    address.setEnabled(false);
    notice.setText("正在等待发送回执，请勿重复发送");
    final Context app = getApplicationContext();
    SENDS.execute(
        () -> {
          AgentCommandDispatcher.Result result;
          try {
            result =
                SMSCommandExecutor.execute(
                    app, new AgentCommand(id, "send_sms", "", recipient, content, selected));
          } catch (RuntimeException e) {
            result = AgentCommandDispatcher.Result.failure("未收到有效发送回执");
          }
          new LocalPhoneStore(app).complete(id, result.success());
          final AgentCommandDispatcher.Result completed = result;
          runOnUiThread(
              () -> {
                if (isDestroyed() || isFinishing()) return;
                sending = false;
                send.setEnabled(true);
                send.setText("发送");
                sim.setEnabled(true);
                address.setEnabled(peer.isEmpty());
                if (completed.success()) {
                  if (body.getText().toString().equals(content)) body.setText("");
                  notice.setText("已发送");
                  if (peer.isEmpty()) {
                    peer = recipient;
                    title.setText(peer);
                    address.setVisibility(View.GONE);
                  }
                } else {
                  notice.setText("发送未确认，请先核对对方是否收到");
                  error("发送未确认：" + completed.error() + "\n未自动重发，请先核对对方是否收到。");
                }
                pendingID = "";
                pendingBody = "";
                signature = "";
                refresh();
              });
        });
    signature = "";
    refresh();
  }

  private void refresh() {
    if (loading || !resumed) return;
    loading = true;
    int token = ++generation;
    String selectedPeer = peer.isEmpty() ? address.getText().toString() : peer;
    READS.execute(
        () -> {
          List<LocalPhonePresentation.Message> selected = new ArrayList<>();
          String failure = "";
          try {
            for (var message : LocalPhoneData.messages(this))
              if (message.type() != 3
                  && LocalPhonePresentation.peer(message.address())
                      .equals(LocalPhonePresentation.peer(selectedPeer))) selected.add(message);
          } catch (RuntimeException e) {
            failure = "系统暂未允许读取短信历史，请检查应用权限";
            for (var message : store.outgoing())
              if (message.type() != 3
                  && LocalPhonePresentation.peer(message.address())
                      .equals(LocalPhonePresentation.peer(selectedPeer))) selected.add(message);
          }
          Collections.sort(
              selected, Comparator.comparingLong(LocalPhonePresentation.Message::date));
          // Resolve each distinct provider subscription once on the reader
          // thread. An inactive or placeholder ID must not map to the default.
          Map<Integer, String> labels = new TreeMap<>();
          for (var message : selected) {
            labels.computeIfAbsent(message.subscription(),
                id -> LocalSubscriptions.incoming(this, id).slot());
          }
          final String error = failure;
          runOnUiThread(
              () -> {
                loading = false;
                if (!resumed
                    || isDestroyed()
                    || token != generation
                    || !LocalPhonePresentation.peer(selectedPeer)
                        .equals(
                            LocalPhonePresentation.peer(
                                peer.isEmpty() ? address.getText().toString() : peer))) return;
                if (!error.isEmpty()) notice.setText(error);
                READS.execute(
                    () -> {
                      if (!resumed || token != generation) return;
                      try {
                        LocalSMSProvider.read(this, selected);
                        LocalSMSProvider.readMMS(this, selected);
                        store.markRead(selected);
                        LocalSMSNotifications.clear(this, selectedPeer);
                      } catch (RuntimeException e) {
                        runOnUiThread(
                            () -> {
                              if (resumed && !isDestroyed()) notice.setText("未能同步系统已读状态，请检查默认短信设置");
                            });
                      }
                    });
                recoverPending(selected);
                render(selected, labels);
              });
        });
  }

  private void recoverPending(List<LocalPhonePresentation.Message> rows) {
    if (pendingID.isEmpty() || sending) return;
    for (var row : store.outgoing())
      if (row.id().equals(pendingID)) {
        if ("sent".equals(row.state()) || "delivered".equals(row.state())) {
          if (body.getText().toString().equals(pendingBody)) body.setText("");
          notice.setText("已发送");
          pendingID = "";
          pendingBody = "";
        } else if ("unconfirmed".equals(row.state())) notice.setText("发送未确认，请先核对对方是否收到");
      }
  }

  private void render(List<LocalPhonePresentation.Message> rows, Map<Integer, String> labels) {
    String key = rows.toString() + labels;
    if (key.equals(signature)) return;
    boolean initial = signature.isEmpty();
    boolean atBottom = scroll.getScrollY() + scroll.getHeight() >= messages.getHeight() - dp(80);
    int y = scroll.getScrollY();
    signature = key;
    messages.removeAllViews();
    for (var m : rows) {
      boolean incoming = m.type() == 1;
      LinearLayout row = LocalPhoneUI.column(this);
      row.setGravity(incoming ? Gravity.START : Gravity.END);
      TextView time =
          LocalPhoneUI.text(
              this, LocalPhonePresentation.time(m.date()), 12, LocalPhoneUI.muted(this));
      row.addView(time);
      TextView bubble =
          LocalPhoneUI.text(
              this,
              m.body(),
              16,
              incoming ? LocalPhoneUI.textColor(this) : LocalPhoneUI.onContainer(this));
      bubble.setAutoLinkMask(
          android.text.util.Linkify.WEB_URLS | android.text.util.Linkify.PHONE_NUMBERS);
      bubble.setLinksClickable(true);
      bubble.setMovementMethod(android.text.method.LinkMovementMethod.getInstance());
      if (m.state().equals("mms_pending")) bubble.setOnClickListener(v -> download(m));
      else if (m.id().startsWith("mms-"))
        bubble.setOnClickListener(
            v -> startActivity(new Intent(this, LocalMMSActivity.class).putExtra("id", m.id())));
      bubble.setOnLongClickListener(
          v -> {
            messageMenu(m);
            return true;
          });
      bubble.setPadding(dp(16), dp(12), dp(16), dp(12));
      bubble.setMaxWidth(Math.max(dp(180), (int) (scroll.getWidth() * .84)));
      bubble.setBackground(
          LocalPhoneUI.shape(
              this, incoming ? LocalPhoneUI.surface(this) : LocalPhoneUI.container(this), 24));
      LinearLayout.LayoutParams bp = new LinearLayout.LayoutParams(-2, -2);
      bp.topMargin = dp(6);
      row.addView(bubble, bp);
      String slot = labels.getOrDefault(m.subscription(), "");
      String label =
          incoming
              ? slot
              : LocalPhonePresentation.stateLabel(m.state()) + (slot.isEmpty() ? "" : " · " + slot);
      if (!label.isEmpty())
        row.addView(
            LocalPhoneUI.text(this, label, 12, LocalPhoneUI.muted(this)),
            LocalPhoneUI.top(this, 4));
      messages.addView(row, LocalPhoneUI.top(this, 14));
    }
    if (rows.isEmpty()) {
      LinearLayout empty = LocalPhoneUI.column(this);
      empty.setGravity(Gravity.CENTER);
      empty.setPadding(dp(20), dp(48), dp(20), dp(48));
      empty.addView(LocalPhoneUI.avatar(this), new LinearLayout.LayoutParams(dp(64), dp(64)));
      TextView caption = LocalPhoneUI.text(this, "发送一条短信开始会话", 16, LocalPhoneUI.muted(this));
      caption.setGravity(Gravity.CENTER);
      empty.addView(caption, LocalPhoneUI.top(this, 16));
      messages.addView(empty);
    }
    scroll.post(
        () -> {
          if (initial || atBottom) scroll.fullScroll(View.FOCUS_DOWN);
          else scroll.scrollTo(0, y);
        });
  }

  private void updateCounter() {
    if (counter == null) return;
    int[] length = android.telephony.SmsMessage.calculateLength(body.getText(), false);
    counter.setText(
        attachment != null ? "彩信 · 已选择附件（1 MB 上限）" : length[0] + " 条短信 · " + length[2] + " 字符剩余");
  }

  private void sendNative(List<String> recipients, String content) {
    if (content.length() > 2000 || (content.trim().isEmpty() && attachment == null)) {
      error("请输入短信内容（最多 2000 字符），或添加彩信附件");
      return;
    }
    if (checkSelfPermission(Manifest.permission.SEND_SMS) != PackageManager.PERMISSION_GRANTED) {
      requestPermissions(new String[] {Manifest.permission.SEND_SMS}, 172);
      return;
    }
    String recipient = String.join(";", recipients);
    int subscription;
    String id;
    try {
      subscription =
          simKey.isEmpty()
              ? SubscriptionManager.getDefaultSmsSubscriptionId()
              : DefaultCallAccount.smsSubscription(DefaultCallAccount.snapshot(this), simKey);
      if (!DefaultCallAccount.validSubscription(subscription))
        throw new IllegalStateException("请先在系统选择默认短信 SIM，或选择本次短信 SIM");
      id =
          store.reserve(
              recipient,
              content + (attachment == null ? "" : "\n[彩信附件]"),
              simKey,
              subscription,
              System.currentTimeMillis());
    } catch (Exception e) {
      error(e.getMessage());
      return;
    }
    pendingID = id;
    pendingBody = content;
    final int sub = subscription;
    final String attempt = id;
    final Uri media = attachment;
    sending = true;
    send.setEnabled(false);
    notice.setText("正在提交发送，请勿重复点击");
    Context app = getApplicationContext();
    SENDS.execute(
        () -> {
          String failure = "";
          try {
            if (media != null || recipients.size() > 1)
              LocalMMS.send(app, attempt, recipients, content, media, sub);
            else LocalSMSDispatcher.send(app, attempt, recipient, content, sub);
          } catch (Exception e) {
            store.state(attempt, "failed");
            failure = e.getMessage() == null ? "未能提交短信" : e.getMessage();
          }
          final String result = failure;
          runOnUiThread(
              () -> {
                sending = false;
                if (isDestroyed() || isFinishing()) return;
                send.setEnabled(true);
                if (result.isEmpty()) {
                  pendingID = "";
                  pendingBody = "";
                  notice.setText("已提交，等待运营商发送回执");
                  if (body.getText().toString().equals(content)) body.setText("");
                  attachment = null;
                  store.draft(recipient, "");
                  if (peer.isEmpty()) {
                    peer = recipient;
                    address.setVisibility(View.GONE);
                    title.setText(peer);
                  }
                  updateCounter();
                } else error(result);
                signature = "";
                refresh();
              });
        });
  }

  private void download(LocalPhonePresentation.Message m) {
    new AlertDialog.Builder(this)
        .setTitle("下载彩信")
        .setMessage("将使用该 SIM 的运营商彩信服务，可能产生流量或彩信费用。")
        .setPositiveButton(
            "下载",
            (d, w) ->
                SENDS.execute(
                    () -> {
                      try {
                        LocalMMS.download(getApplicationContext(), m.id());
                      } catch (Exception e) {
                        runOnUiThread(() -> error(e.getMessage()));
                      }
                    }))
        .setNegativeButton("取消", null)
        .show();
  }

  private void messageMenu(LocalPhonePresentation.Message m) {
    new AlertDialog.Builder(this)
        .setTitle("短信操作")
        .setItems(
            new String[] {"复制", "转发", "分享", "删除"},
            (d, i) -> {
              if (i == 0)
                getSystemService(ClipboardManager.class)
                    .setPrimaryClip(ClipData.newPlainText("短信", m.body()));
              else if (i == 1)
                startActivity(
                    new Intent(this, LocalSMSActivity.class).putExtra("sms_body", m.body()));
              else if (i == 2)
                startActivity(
                    Intent.createChooser(
                        new Intent(Intent.ACTION_SEND)
                            .setType("text/plain")
                            .putExtra(Intent.EXTRA_TEXT, m.body()),
                        "分享短信"));
              else confirmDelete(java.util.Arrays.asList(m));
            })
        .show();
  }

  private void deleteThread() {
    String selected = peer.isEmpty() ? address.getText().toString() : peer;
    READS.execute(
        () -> {
          List<LocalPhonePresentation.Message> rows = new ArrayList<>();
          try {
            for (var m : LocalPhoneData.messages(this))
              if (LocalPhonePresentation.peer(m.address())
                  .equals(LocalPhonePresentation.peer(selected))) rows.add(m);
            runOnUiThread(() -> confirmDelete(rows));
          } catch (Exception e) {
            runOnUiThread(() -> error(e.getMessage()));
          }
        });
  }

  private void confirmDelete(List<LocalPhonePresentation.Message> rows) {
    if (!DefaultSMSRole.held(this)) {
      error("删除系统短信需要先设为默认短信应用");
      return;
    }
    new AlertDialog.Builder(this)
        .setTitle("删除短信？")
        .setMessage("将删除所选短信及其附件，此操作无法撤销。")
        .setNegativeButton("取消", null)
        .setPositiveButton(
            "删除",
            (d, w) ->
                READS.execute(
                    () -> {
                      try {
                        for (var m : rows) LocalSMSProvider.delete(this, m);
                        runOnUiThread(
                            () -> {
                              signature = "";
                              refresh();
                            });
                      } catch (Exception e) {
                        runOnUiThread(() -> error(e.getMessage()));
                      }
                    }))
        .show();
  }

  @Override
  protected void onActivityResult(int request, int result, Intent data) {
    super.onActivityResult(request, result, data);
    if (result != RESULT_OK || data == null) return;
    if (request == 178) {
      String value = data.getStringExtra("number");
      if (value != null && peer.isEmpty())
        address.setText(
            address.getText().toString().trim().isEmpty()
                ? value
                : address.getText() + ";" + value);
    }
    if (request == 179 && data.getData() != null) {
      attachment = data.getData();
      try {
        getContentResolver()
            .takePersistableUriPermission(attachment, Intent.FLAG_GRANT_READ_URI_PERMISSION);
      } catch (SecurityException ignored) {
      }
      updateCounter();
    }
  }

  private void error(String message) {
    new AlertDialog.Builder(this)
        .setTitle("提示")
        .setMessage(message == null ? "暂时无法完成，请稍后重试" : message)
        .setPositiveButton("确定", null)
        .show();
  }

  @Override
  protected void onResume() {
    super.onResume();
    resumed = true;
    handler.post(poll);
  }

  @Override
  protected void onPause() {
    store.draft(peer.isEmpty() ? address.getText().toString() : peer, body.getText().toString());
    resumed = false;
    generation++;
    handler.removeCallbacks(poll);
    super.onPause();
  }

  @Override
  protected void onSaveInstanceState(Bundle out) {
    if (attachment != null) out.putString("attachment", attachment.toString());
    out.putString("peer", peer);
    out.putString("address", address.getText().toString());
    out.putString("body", body.getText().toString());
    out.putString("sim", simKey);
    out.putString("sim_title", simTitle);
    out.putString("pending", pendingID);
    out.putString("pending_body", pendingBody);
    super.onSaveInstanceState(out);
  }

  private int dp(int n) {
    return LocalPhoneUI.dp(this, n);
  }
}
