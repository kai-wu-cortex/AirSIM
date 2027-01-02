package com.airsim.phonecontrol;

import android.app.PendingIntent;
import android.content.ComponentName;
import android.content.Context;
import android.content.pm.PackageManager;
import android.os.Build;
import android.telecom.PhoneAccount;
import android.telecom.PhoneAccountHandle;
import android.telecom.TelecomManager;
import android.telephony.SmsManager;
import android.telephony.TelephonyManager;
import java.util.ArrayList;
import java.util.List;

/** Exercise the full remote SMS route without a modem or a privileged process. */
public final class SMSRoutingTests {
    public static void main(String[] args) {
        Build.VERSION.SDK_INT = 29;
        Context context = new Context();
        context.packages = new PackageManager();
        context.packages.features.add("android.hardware.telephony");
        String secondSim = configureDualSim(context);
        AgentCommand command = new AgentCommand("fixture", "send_sms", "", "10000", "fixture", "");
        List<Integer> history = new ArrayList<>();
        SMSCommandExecutor.setSuccessObserver((message, sub, start) -> history.add(sub));
        SMSCommandExecutor.setRootSender((number, body, sub) -> {
            throw new AssertionError("Android 10 must skip su before submission");
        });
        if (!SMSCommandExecutor.execute(context, command).success())
            throw new AssertionError("root-only route did not reach system sender");
        checkSystem(context, 1, 7, 1);

        SmsManager.segments = 2;
        SMSCommandExecutor.setPrivilegedSender((number, body, sub) ->
                PrivilegedSmsConfirmation.send(context, number, body, sub,
                        callbacks -> SMSPrivilegedResult.preDispatchFailure(29, 0)));
        String result = SMSCommandExecutor.sendFromVoBLE(context, "fixture2", "10000", "fixture", secondSim);
        if (!"ok:2".equals(result)) throw new AssertionError("Sui multipart route: " + result);
        checkSystem(context, 2, 73, 3);
        SmsManager.result = 4;
        if (SMSCommandExecutor.execute(context, command).success())
            throw new AssertionError("failed callback reported success");
        checkSystem(context, 3, 7, 5);
        if (!history.equals(List.of(7, 73))) throw new AssertionError("wrong confirmed SIMs: " + history);

        SMSCommandExecutor.setPrivilegedSender((number, body, sub) -> "ok:1");
        if (!SMSCommandExecutor.execute(context, command).success() || history.size() != 3)
            throw new AssertionError("working Shizuku route skipped");
        SMSCommandExecutor.setPrivilegedSender((number, body, sub) -> "error:send_unknown:NullPointerException");
        if (SMSCommandExecutor.execute(context, command).success() || history.size() != 3)
            throw new AssertionError("unknown dispatch reported success");
        checkSystem(context, 3, 7, 5);
        System.out.println("SMSRoutingTests passed: Android 10 root, Sui, SIM 2, multipart, rejection and no resend");
    }

    private static String configureDualSim(Context context) {
        var component = new ComponentName("phone", "ConnectionService");
        var first = new PhoneAccountHandle(component, "one");
        var second = new PhoneAccountHandle(component, "two");
        var telecom = new TelecomManager();
        telecom.enabled = List.of(first, second);
        for (var handle : telecom.enabled)
            telecom.accounts.put(handle, new PhoneAccount(handle, "Carrier", PhoneAccount.CAPABILITY_SIM_SUBSCRIPTION));
        context.setSystemService(TelecomManager.class, telecom);
        var phone = new TelephonyManager() {
            @Override public TelephonyManager createForPhoneAccountHandle(PhoneAccountHandle handle) {
                var scoped = new TelephonyManager();
                scoped.subscriptionId = first.equals(handle) ? 7 : 73;
                return scoped;
            }
        };
        phone.smsCapable = true;
        context.setSystemService(TelephonyManager.class, phone);
        return DefaultCallAccount.snapshot(context).accounts().get(1).key();
    }

    private static void checkSystem(Context context, int submissions, int subscription, int unregisters) {
        if (SmsManager.submissions != submissions || SmsManager.sentSubscription != subscription)
            throw new AssertionError("wrong number of submissions or lost SIM");
        if (context.receiver != null || context.unregisters != unregisters || SmsSendConfirmationGate.isArmed()
                || PendingIntent.created.stream().anyMatch(callback -> !callback.cancelled))
            throw new AssertionError("callback or confirmation gate left active");
    }
}
