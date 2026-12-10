package com.airsim.phonecontrol;

import android.app.*;
import android.content.*;
import android.os.*;
import android.view.*;
import android.widget.*;
import java.util.concurrent.*;

public final class LocalContactsActivity extends Activity {
  private final ExecutorService reads = Executors.newSingleThreadExecutor();
  private LinearLayout list;
  private EditText search;
  private boolean favorites;
  private int generation;

  @Override
  protected void onCreate(Bundle state) {
    LocalPhoneUI.theme(this);
    super.onCreate(state);
    LinearLayout root = LocalPhoneUI.column(this);
    root.setPadding(20, 20, 20, 20);
    root.setBackgroundColor(LocalPhoneUI.bg(this));
    LocalPhoneUI.insets(this, root);
    TextView back = LocalPhoneUI.button(this, "‹ 返回电话", false);
    back.setOnClickListener(v -> finish());
    root.addView(back);
    root.addView(LocalPhoneUI.title(this, "联系人"), LocalPhoneUI.top(this, 16));
    search = LocalPhoneUI.input(this, "搜索姓名或号码", android.text.InputType.TYPE_CLASS_TEXT);
    root.addView(search, LocalPhoneUI.top(this, 12));
    TextView filter = LocalPhoneUI.button(this, "全部联系人 ▾", false);
    filter.setOnClickListener(
        v -> {
          favorites = !favorites;
          filter.setText(favorites ? "已收藏 ▾" : "全部联系人 ▾");
          refresh();
        });
    root.addView(filter, LocalPhoneUI.top(this, 8));
    list = LocalPhoneUI.column(this);
    root.addView(LocalPhoneUI.scroll(this, list), new LinearLayout.LayoutParams(-1, 0, 1));
    setContentView(root);
    search.addTextChangedListener(
        new android.text.TextWatcher() {
          public void beforeTextChanged(CharSequence s, int a, int b, int c) {}

          public void onTextChanged(CharSequence s, int a, int b, int c) {
            refresh();
          }

          public void afterTextChanged(android.text.Editable s) {}
        });
    if (checkSelfPermission(android.Manifest.permission.READ_CONTACTS)
        != android.content.pm.PackageManager.PERMISSION_GRANTED)
      requestPermissions(new String[] {android.Manifest.permission.READ_CONTACTS}, 174);
    else refresh();
  }

  private void refresh() {
    if (checkSelfPermission(android.Manifest.permission.READ_CONTACTS)
        != android.content.pm.PackageManager.PERMISSION_GRANTED) return;
    int token = ++generation;
    String query = search.getText().toString();
    boolean onlyStarred = favorites;
    reads.execute(
        () -> {
          try {
            var rows = LocalContacts.list(this, query, onlyStarred);
            runOnUiThread(
                () -> {
                  if (isDestroyed() || token != generation) return;
                  list.removeAllViews();
                  for (var row : rows) {
                    TextView view =
                        LocalPhoneUI.button(this, row.name() + "\n" + row.number(), false);
                    view.setGravity(Gravity.START | Gravity.CENTER_VERTICAL);
                    view.setOnClickListener(
                        v -> {
                          if (getIntent().getBooleanExtra("pick", false)) {
                            setResult(RESULT_OK, new Intent().putExtra("number", row.number()));
                            finish();
                          } else
                            new AlertDialog.Builder(this)
                                .setTitle(row.name())
                                .setItems(
                                    new String[] {"拨号", "发送短信", "查看／编辑联系人"},
                                    (d, i) -> {
                                      if (i == 0) {
                                        startActivity(
                                            new Intent(this, MainActivity.class)
                                                .setAction(Intent.ACTION_DIAL)
                                                .setData(
                                                    android.net.Uri.parse(
                                                        "tel:"
                                                            + android.net.Uri.encode(
                                                                row.number()))));
                                      } else if (i == 1)
                                        startActivity(
                                            new Intent(this, LocalSMSActivity.class)
                                                .putExtra("address", row.number()));
                                      else startActivity(LocalContacts.view(row));
                                    })
                                .show();
                        });
                    list.addView(view, LocalPhoneUI.top(this, 6));
                  }
                  if (rows.isEmpty())
                    list.addView(
                        LocalPhoneUI.text(this, "没有符合条件的联系人", 16, LocalPhoneUI.muted(this)));
                });
          } catch (RuntimeException e) {
            runOnUiThread(
                () -> {
                  if (!isDestroyed()) {
                    list.removeAllViews();
                    list.addView(
                        LocalPhoneUI.text(this, "无法读取联系人，请检查授权", 16, LocalPhoneUI.error(this)));
                  }
                });
          }
        });
  }

  @Override
  public void onRequestPermissionsResult(int r, String[] p, int[] g) {
    super.onRequestPermissionsResult(r, p, g);
    refresh();
  }

  @Override
  protected void onDestroy() {
    generation++;
    reads.shutdownNow();
    super.onDestroy();
  }
}
