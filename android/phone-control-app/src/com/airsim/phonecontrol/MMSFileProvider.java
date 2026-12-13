package com.airsim.phonecontrol;

import android.content.*;
import android.database.*;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;
import java.io.*;

/** Only the exact opaque MMS transaction/attachment URI is granted to its recipient. */
public final class MMSFileProvider extends ContentProvider {
  static File directory(Context c) {
    File d = new File(c.getFilesDir(), "local-mms");
    if (!d.isDirectory() && !d.mkdirs()) throw new IllegalStateException("无法保存彩信文件");
    return d;
  }

  static File file(Context c, String name) throws IOException {
    if (name == null || !name.matches("[a-f0-9-]{36}\\.(pdu|bin)"))
      throw new FileNotFoundException("Invalid MMS file");
    File d = directory(c).getCanonicalFile(), f = new File(d, name).getCanonicalFile();
    if (!d.equals(f.getParentFile()) || java.nio.file.Files.isSymbolicLink(f.toPath()))
      throw new FileNotFoundException("Invalid MMS path");
    return f;
  }

  static Uri uri(Context c, String name) {
    return new Uri.Builder()
        .scheme("content")
        .authority(c.getPackageName() + ".mms-files")
        .appendPath(name)
        .build();
  }

  @Override
  public boolean onCreate() {
    return true;
  }

  private File resolve(Uri u) throws FileNotFoundException {
    if (!"content".equals(u.getScheme())
        || !(getContext().getPackageName() + ".mms-files").equals(u.getAuthority())
        || u.getPathSegments().size() != 1) throw new FileNotFoundException("Invalid URI");
    try {
      return file(getContext(), u.getLastPathSegment());
    } catch (IOException e) {
      throw new FileNotFoundException("Invalid file");
    }
  }

  @Override
  public ParcelFileDescriptor openFile(Uri u, String mode) throws FileNotFoundException {
    if (!"r".equals(mode) && !"w".equals(mode) && !"rw".equals(mode))
      throw new FileNotFoundException("Invalid mode");
    if (!"r".equals(mode) && !u.getLastPathSegment().endsWith(".pdu"))
      throw new FileNotFoundException("Read only");
    return ParcelFileDescriptor.open(resolve(u), ParcelFileDescriptor.parseMode(mode));
  }

  @Override
  public String getType(Uri u) {
    return u.getLastPathSegment() != null && u.getLastPathSegment().endsWith(".pdu")
        ? "application/vnd.wap.mms-message"
        : "application/octet-stream";
  }

  @Override
  public Cursor query(Uri u, String[] projection, String selection, String[] args, String sort) {
    try {
      File f = resolve(u);
      MatrixCursor q =
          new MatrixCursor(new String[] {OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE});
      q.addRow(new Object[] {f.getName(), f.length()});
      return q;
    } catch (Exception e) {
      throw new IllegalArgumentException(e);
    }
  }

  @Override
  public Uri insert(Uri u, ContentValues v) {
    throw new UnsupportedOperationException();
  }

  @Override
  public int delete(Uri u, String s, String[] a) {
    throw new UnsupportedOperationException();
  }

  @Override
  public int update(Uri u, ContentValues v, String s, String[] a) {
    throw new UnsupportedOperationException();
  }
}
