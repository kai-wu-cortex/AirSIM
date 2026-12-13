package com.airsim.phonecontrol;

import android.app.*;
import android.content.*;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import android.widget.*;
import java.io.*;
import java.nio.file.Files;
import java.util.*;
import java.util.concurrent.*;

/** Displays carrier MMS text and opens individual attachments via one-time private URI grants. */
public final class LocalMMSActivity extends Activity {
  private static final ExecutorService WORK = Executors.newSingleThreadExecutor();

  record Part(String id, String type, String text) {}

  private LinearLayout content;

  @Override
  protected void onCreate(Bundle state) {
    LocalPhoneUI.theme(this);
    super.onCreate(state);
    LinearLayout root = LocalPhoneUI.column(this);
    root.setPadding(20, 20, 20, 20);
    root.setBackgroundColor(LocalPhoneUI.bg(this));
    LocalPhoneUI.insets(this, root);
    TextView back = LocalPhoneUI.button(this, "‹ 返回彩信", false);
    back.setOnClickListener(v -> finish());
    root.addView(back);
    content = LocalPhoneUI.column(this);
    root.addView(LocalPhoneUI.scroll(this, content));
    setContentView(root);
    String id = getIntent().getStringExtra("id");
    if (id == null || !id.matches("mms-[0-9]+")) {
      finish();
      return;
    }
    WORK.execute(
        () -> {
          List<Part> parts = new ArrayList<>();
          try (Cursor q =
              getContentResolver()
                  .query(
                      Uri.parse("content://mms/" + id.substring(4) + "/part"),
                      new String[] {"_id", "ct", "text"},
                      null,
                      null,
                      null)) {
            if (q != null)
              while (q.moveToNext())
                parts.add(new Part(q.getString(0), q.getString(1), q.getString(2)));
            runOnUiThread(
                () -> {
                  if (isDestroyed()) return;
                  for (Part p : parts) {
                    if (p.type() != null && p.type().startsWith("text/")) {
                      TextView text =
                          LocalPhoneUI.text(
                              this,
                              p.text() == null ? "" : p.text(),
                              18,
                              LocalPhoneUI.textColor(this));
                      text.setTextIsSelectable(true);
                      content.addView(text, LocalPhoneUI.top(this, 12));
                    } else if (p.type() != null && !p.type().equals("application/smil")) {
                      TextView open = LocalPhoneUI.button(this, "打开附件 · " + p.type(), false);
                      open.setOnClickListener(v -> open(p));
                      content.addView(open, LocalPhoneUI.top(this, 12));
                    }
                  }
                });
          } catch (Exception e) {
            runOnUiThread(() -> error("无法读取彩信，请检查短信权限"));
          }
        });
  }

  private void open(Part part) {
    WORK.execute(
        () -> {
          try {
            byte[] data =
                LocalMMS.bytes(
                    getContentResolver()
                        .openInputStream(Uri.parse("content://mms/part/" + part.id())));
            String name = UUID.randomUUID() + ".bin";
            Files.write(MMSFileProvider.file(this, name).toPath(), data);
            Uri uri = MMSFileProvider.uri(this, name);
            runOnUiThread(
                () -> {
                  try {
                    Intent open =
                        new Intent(Intent.ACTION_VIEW)
                            .setDataAndType(uri, part.type())
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
                    open.setClipData(ClipData.newRawUri("彩信附件", uri));
                    startActivity(Intent.createChooser(open, "打开彩信附件"));
                  } catch (RuntimeException e) {
                    error("没有可以打开该附件的应用");
                  }
                });
          } catch (Exception e) {
            runOnUiThread(() -> error("附件无法打开，或超过 1 MB 上限"));
          }
        });
  }

  private void error(String value) {
    if (!isDestroyed())
      new AlertDialog.Builder(this)
          .setTitle("彩信")
          .setMessage(value)
          .setPositiveButton("确定", null)
          .show();
  }
}
