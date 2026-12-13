package com.airsim.phonecontrol;

import android.Manifest;
import android.content.*;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.net.Uri;
import android.provider.ContactsContract;
import java.util.*;

final class LocalContacts {
  record Entry(String id, String name, String number, boolean starred, String lookup) {}

  static String name(Context c, String number) {
    if (number == null
        || number.isEmpty()
        || c.checkSelfPermission(Manifest.permission.READ_CONTACTS)
            != PackageManager.PERMISSION_GRANTED) return number == null ? "" : number;
    try (Cursor q =
        c.getContentResolver()
            .query(
                Uri.withAppendedPath(
                    ContactsContract.PhoneLookup.CONTENT_FILTER_URI, Uri.encode(number)),
                new String[] {ContactsContract.PhoneLookup.DISPLAY_NAME},
                null,
                null,
                null)) {
      if (q != null && q.moveToFirst() && q.getString(0) != null) return q.getString(0);
    } catch (RuntimeException ignored) {
    }
    return number;
  }

  static List<Entry> list(Context c, String query, boolean favorites) {
    List<Entry> result = new ArrayList<>();
    String selection = favorites ? ContactsContract.CommonDataKinds.Phone.STARRED + "=1" : null;
    try (Cursor q =
        c.getContentResolver()
            .query(
                ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                new String[] {"contact_id", "display_name", "data1", "starred", "lookup"},
                selection,
                null,
                "sort_key ASC")) {
      if (q != null)
        while (q.moveToNext()) {
          String name = q.getString(1), number = q.getString(2);
          if (number == null || number.trim().isEmpty()) continue;
          name = name == null ? number : name;
          if (!query.isEmpty()
              && !(name + " " + number)
                  .toLowerCase(Locale.ROOT)
                  .contains(query.toLowerCase(Locale.ROOT))) continue;
          result.add(new Entry(q.getString(0), name, number, q.getInt(3) != 0, q.getString(4)));
          if (result.size() >= 2000) break;
        }
    }
    return result;
  }

  static Intent view(Entry entry) {
    return new Intent(Intent.ACTION_VIEW)
        .setData(
            ContactsContract.Contacts.getLookupUri(Long.parseLong(entry.id()), entry.lookup()));
  }

  static Intent save(String number) {
    return new Intent(Intent.ACTION_INSERT_OR_EDIT)
        .setType(ContactsContract.Contacts.CONTENT_ITEM_TYPE)
        .putExtra(ContactsContract.Intents.Insert.PHONE, number);
  }
}
