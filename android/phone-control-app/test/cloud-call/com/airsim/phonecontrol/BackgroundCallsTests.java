package com.airsim.phonecontrol;

import android.app.AppOpsManager;
import android.app.role.RoleManager;
import android.content.Context;
import android.telecom.TelecomManager;

import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;

/** Production setup and authorization checks with simulated platform services. Never launches su. */
public final class BackgroundCallsTests {
    private final Context context = new Context();
    private final RoleManager roles = new RoleManager();
    private final TelecomManager telecom = new TelecomManager();
    private final AppOpsManager ops = new AppOpsManager();
    private int writes;
    private boolean refuse;

    public static void main(String[] args) throws Exception {
        new BackgroundCallsTests().run();
        System.out.println("BackgroundCallsTests passed: consent, audio, denial, role isolation, restore");
    }

    private void run() throws Exception {
        context.setSystemService(RoleManager.class, roles);
        context.setSystemService(TelecomManager.class, telecom);
        context.setSystemService(AppOpsManager.class, ops);
        RuntimeMode.standalone = true;
        check(BackgroundCalls.canExecute(context, "dial"), "default dialer remains supported");
        roles.held = false;
        check(BackgroundCalls.needsChoice(context), "ask before role automation");
        check(!BackgroundCalls.canExecute(context, "dial"), "no role or permission");
        telecom.inCall = true;
        change(true);
        check(!BackgroundCalls.enabled(context) && writes == 0, "no switch during a call");
        telecom.inCall = false;
        refuse = true;
        change(true);
        check(BackgroundCalls.enabled(context.reopen()) && !BackgroundCalls.needsChoice(context),
                "denial must not fall back to role automation");
        check(!BackgroundCalls.available(context) && BackgroundCalls.canExecute(context, "send_sms"),
                "SMS independent from failed grant");
        refuse = false;
        change(true);
        check(BackgroundCalls.available(context), "verified permission and active component");
        check(!BackgroundCalls.quietOutput(context) && !BackgroundCalls.sleep(context), "experiments default off");
        BackgroundCalls.setQuietOutput(context, true);
        check(BackgroundCalls.quietOutput(context.reopen()) && !BackgroundCalls.sleep(context), "independent output");
        BackgroundCalls.setSleep(context, true);
        check(BackgroundCalls.sleep(context.reopen()), "sleep opt-in persisted");
        check(!BackgroundCalls.canExecute(context, "answer") && BackgroundCalls.canExecute(context, "end"),
                "no new audio without bridge but hangup still works");
        ShizukuBridgeManager.ready = true;
        check(BackgroundCalls.canExecute(context, "dial"), "nondefault call management");
        check(BackgroundCalls.status(context).contains("等待"), "permission alone is not a callback");
        BackgroundCalls.receivedCall();
        check(BackgroundCalls.status(context).contains("已收到"), "callback observed");
        telecom.ongoingPermission = false;
        check(!BackgroundCalls.canExecute(context, "dial"), "live grant revocation");
        telecom.ongoingPermission = true;
        refuse = true;
        change(false);
        check(BackgroundCalls.pendingRestore(context) && !BackgroundCalls.available(context),
                "disable component even when restore fails");
        check(!BackgroundCalls.quietOutput(context) && !BackgroundCalls.sleep(context), "standard mode reset");
        refuse = false;
        change(false);
        check(!BackgroundCalls.pendingRestore(context) && ops.mode == 3, "retry restores original mode");
        ops.mode = 0;
        telecom.ongoingPermission = true;
        int before = writes;
        change(true);
        check(!BackgroundCalls.quietOutput(context) && !BackgroundCalls.sleep(context), "no stale opt-in");
        change(false);
        check(writes == before && ops.mode == 0, "preserve preexisting grants");
        RuntimeMode.standalone = false;
        change(true);
        check(!BackgroundCalls.enabled(context), "AVF unaffected");
    }

    private void change(boolean enable) throws Exception {
        var finished = new CompletableFuture<String>();
        BackgroundCalls.change(context, enable, (uid, name, op, mode) -> {
            writes++;
            if (refuse) throw new java.io.IOException();
            ops.mode = mode;
            telecom.ongoingPermission = mode == 0;
        }, finished::complete);
        finished.get(3, TimeUnit.SECONDS);
    }

    private static void check(boolean value, String message) {
        if (!value) throw new AssertionError(message);
    }
}
