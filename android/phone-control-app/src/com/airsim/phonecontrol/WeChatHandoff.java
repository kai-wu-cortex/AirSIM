package com.airsim.phonecontrol;

import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Locale;

/** RAM-only, foreground, single call and single client. Never persisted or rearmed by a peer. */
final class WeChatHandoff {
    static final WeChatHandoff local = new WeChatHandoff();
    private final SecureRandom random = new SecureRandom();
    private String owner, pin;
    private long deadline;
    private int attempts;
    private Session active;
    private String result = "";

    static final class Session {
        final String owner;
        final Runnable disconnect;
        volatile boolean open = true;
        volatile boolean ready;
        volatile int up, down, upVoice, downVoice;

        Session(String owner, Runnable disconnect) {
            this.owner = owner;
            this.disconnect = disconnect;
        }
    }

    static boolean validOwner(String owner) {
        return owner != null && owner.matches("[1-9][0-9]{0,9}/[1-9][0-9]{0,9}");
    }

    synchronized String arm(String owner, long now) {
        if (!validOwner(owner) || active != null)
            throw new IllegalStateException("未确认微信语音通话");
        this.owner = owner;
        result = "";
        attempts = 0;
        deadline = now + 60_000L;
        return pin = String.format(Locale.ROOT, "%06d", random.nextInt(1_000_000));
    }

    synchronized boolean enabled(long now) {
        if (pin != null && now >= deadline) {
            pin = owner = null;
            result = "接力码已过期，请重新允许";
        }
        return pin != null || active != null;
    }

    synchronized Session claim(byte[] secret, String nonce, byte[] proof, long now, Runnable disconnect) {
        if (!enabled(now) || pin == null) return null;
        if (!MessageDigest.isEqual(WeChatWire.claim(secret, nonce, pin), proof)) {
            if (++attempts >= 3) {
                pin = owner = null;
                result = "接力码错误次数过多，请重新允许";
            }
            return null;
        }
        active = new Session(owner, disconnect);
        pin = owner = null;
        return active;
    }

    synchronized void finish(Session session, String message) {
        if (active != session || session == null) return;
        active = null;
        session.open = false;
        result = message;
        session.disconnect.run();
    }

    synchronized void cancel() {
        pin = owner = null;
        finish(active, "");
        result = "";
    }

    synchronized String status(long now) {
        if (!enabled(now)) return result;
        if (active == null)
            return "接力码  " + pin + "  ·  " + ((deadline - now + 999) / 1000) + " 秒\n在已配对的 iPhone 上输入此码";
        if (!active.ready) return "正在验证微信通话与双向音频路由…";
        return "微信已转到 iPhone · 安卓音频已重定向\n"
                + "下行 " + active.down + " 帧（有信号 " + active.downVoice + "）\n"
                + "上行 " + active.up + " 帧（有信号 " + active.upVoice + "）";
    }
}
