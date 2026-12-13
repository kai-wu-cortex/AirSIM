package com.airsim.phonecontrol;

import android.app.*;
import android.content.*;
import android.net.Uri;
import android.os.Build;
import java.util.*;

final class LocalSMSNotifications {
  static int id(String peer) {
    return 0x40000000 | (LocalPhonePresentation.peer(peer).hashCode() & 0x0fffffff);
  }

  static void show(Context c, String peer, String text) {
    show(c, peer, text, -1);
  }

  static void show(Context c, String peer, String text, int sub) {
    NotificationManager manager = c.getSystemService(NotificationManager.class);
    if (manager == null) return;
    manager.createNotificationChannel(
        new NotificationChannel("local-sms", "本机短信", NotificationManager.IMPORTANCE_HIGH));
    Intent open =
        new Intent(c, LocalSMSActivity.class)
            .setData(Uri.parse("airsim-sms://thread/" + Uri.encode(peer)))
            .putExtra("address", peer);
    Notification.Builder builder =
        new Notification.Builder(c, "local-sms")
            .setSmallIcon(android.R.drawable.stat_notify_chat)
            .setContentTitle(LocalContacts.name(c, peer))
            .setContentText(text)
            .setStyle(new Notification.BigTextStyle().bigText(text))
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentIntent(
                PendingIntent.getActivity(
                    c,
                    id(peer),
                    open,
                    PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE))
            .setAutoCancel(true);
    if (DefaultSMSRole.held(c) && !SMSPayloadPolicy.normalizeDestination(peer).isEmpty()) {
      ArrayList<String> ids = new ArrayList<>();
      try {
        for (var m : LocalPhoneData.messages(c))
          if (m.type() == 1
              && !m.read()
              && LocalPhonePresentation.peer(m.address()).equals(LocalPhonePresentation.peer(peer)))
            ids.add(m.id());
      } catch (RuntimeException ignored) {
      }
      builder.addAction(
          new Notification.Action.Builder(null, "标为已读", action(c, peer, sub, ids, false)).build());
      if (sub >= 0) {
        RemoteInput input = new RemoteInput.Builder("reply").setLabel("回复短信").build();
        builder.addAction(
            new Notification.Action.Builder(null, "回复", action(c, peer, sub, ids, true))
                .addRemoteInput(input)
                .setAllowGeneratedReplies(false)
                .build());
      }
    }
    try {
      manager.notify(id(peer), builder.build());
    } catch (SecurityException ignored) {
    }
  }

  private static PendingIntent action(
      Context c, String peer, int sub, ArrayList<String> ids, boolean reply) {
    Intent intent =
        new Intent(c, LocalSMSActionReceiver.class)
            .setData(
                new Uri.Builder()
                    .scheme("airsim-sms-action")
                    .authority(reply ? "reply" : "read")
                    .appendPath(peer)
                    .build())
            .putExtra("peer", peer)
            .putExtra("sub", sub)
            .putStringArrayListExtra("ids", ids);
    int flags =
        PendingIntent.FLAG_UPDATE_CURRENT
            | (reply
                ? (Build.VERSION.SDK_INT >= 31 ? PendingIntent.FLAG_MUTABLE : 0)
                : PendingIntent.FLAG_IMMUTABLE);
    return PendingIntent.getBroadcast(c, 0, intent, flags);
  }

  static void clear(Context c, String peer) {
    NotificationManager n = c.getSystemService(NotificationManager.class);
    if (n != null) n.cancel(id(peer));
  }
}
