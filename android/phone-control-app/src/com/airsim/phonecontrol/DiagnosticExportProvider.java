package com.airsim.phonecontrol;

import android.app.Activity;
import android.content.*;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;
import java.io.*;

/** No public access: Android grants the chosen share target read access to one URI. */
public final class DiagnosticExportProvider extends ContentProvider {
    static void share(Activity activity, String subject, String chooser, String text) throws IOException {
        File file = DiagnosticExportFiles.write(activity.getCacheDir(), text, System.currentTimeMillis());
        Uri uri = new Uri.Builder().scheme("content").authority(activity.getPackageName() + ".diagnostic-exports")
                .appendPath(file.getName()).build();
        Intent send = new Intent(Intent.ACTION_SEND).setType("text/plain")
                .putExtra(Intent.EXTRA_SUBJECT, subject).putExtra(Intent.EXTRA_STREAM, uri)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        send.setClipData(ClipData.newRawUri(subject, uri));
        Intent request = Intent.createChooser(send, chooser);
        request.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        request.setClipData(send.getClipData());
        activity.startActivity(request);
    }
    @Override public boolean onCreate() { return true; }
    private File file(Uri uri) throws FileNotFoundException {
        if (!"content".equals(uri.getScheme())
                || !(getContext().getPackageName() + ".diagnostic-exports").equals(uri.getAuthority())
                || uri.getPathSegments().size() != 1 || uri.getQuery() != null || uri.getFragment() != null)
            throw new FileNotFoundException("Invalid export URI");
        try { return DiagnosticExportFiles.resolve(getContext().getCacheDir(), uri.getLastPathSegment()); }
        catch (IOException error) { throw new FileNotFoundException("Invalid export file"); }
    }
    @Override public String getType(Uri uri) { return "text/plain"; }
    @Override public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        if (!"r".equals(mode)) throw new FileNotFoundException("Read-only export");
        return ParcelFileDescriptor.open(file(uri), ParcelFileDescriptor.MODE_READ_ONLY);
    }
    @Override public Cursor query(Uri uri, String[] projection, String selection, String[] args, String sort) {
        try {
            File file = file(uri);
            String[] columns = projection == null ? new String[]{OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE} : projection;
            MatrixCursor cursor = new MatrixCursor(columns, 1);
            Object[] values = new Object[columns.length];
            for (int i = 0; i < columns.length; i++) {
                if (OpenableColumns.DISPLAY_NAME.equals(columns[i])) values[i] = file.getName();
                else if (OpenableColumns.SIZE.equals(columns[i])) values[i] = file.length();
            }
            cursor.addRow(values);
            return cursor;
        } catch (FileNotFoundException error) { throw new IllegalArgumentException("Invalid export", error); }
    }
    @Override public Uri insert(Uri uri, ContentValues values) { throw new UnsupportedOperationException("Read only"); }
    @Override public int update(Uri uri, ContentValues values, String selection, String[] args) { throw new UnsupportedOperationException("Read only"); }
    @Override public int delete(Uri uri, String selection, String[] args) { throw new UnsupportedOperationException("Read only"); }
}
