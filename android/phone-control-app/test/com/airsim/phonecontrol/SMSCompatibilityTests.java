package com.airsim.phonecontrol;

import android.content.Context;
import android.os.Build;
import android.telephony.SmsManager;
import android.telephony.TelephonyManager;

public final class SMSCompatibilityTests {
    public static void main(String[] args) throws Exception {
        for (int sdk = 29; sdk <= 37; sdk++) {
            Build.VERSION.SDK_INT = sdk;
            Context context = new Context();
            context.setSystemService(SmsManager.class, SmsManager.getDefault());
            context.getPackageManager().features.add("android.hardware.telephony");
            TelephonyManager phone = new TelephonyManager();
            context.setSystemService(TelephonyManager.class, phone);
            if (SMSCommandExecutor.supportsSystemSMS(context)) {
                throw new AssertionError("data-only device accepted on API " + sdk);
            }
            phone.smsCapable = sdk < 35;
            phone.deviceSmsCapable = sdk >= 35;
            if (!SMSCommandExecutor.supportsSystemSMS(context)) {
                throw new AssertionError("SMS-capable phone rejected on API " + sdk);
            }
            Context wifi = new Context();
            wifi.setSystemService(TelephonyManager.class, phone);
            if (SMSCommandExecutor.supportsSystemSMS(wifi)) throw new AssertionError("Wi-Fi-only accepted");

            context.setSystemService(TelephonyManager.class, null);
            if (SMSCommandExecutor.supportsSystemSMS(context)) throw new AssertionError("missing service accepted");
            context.setSystemService(TelephonyManager.class, new TelephonyManager() {
                @Override public boolean isSmsCapable() { throw new UnsupportedOperationException(); }
                @Override public boolean isDeviceSmsCapable() { throw new UnsupportedOperationException(); }
            });
            if (SMSCommandExecutor.supportsSystemSMS(context)) throw new AssertionError("failed probe accepted");
            if (sdk >= 33) {
                context.getPackageManager().features.remove("android.hardware.telephony");
                context.getPackageManager().features.add("android.hardware.telephony.messaging");
                if (!SMSCommandExecutor.supportsSystemSMS(context)) throw new AssertionError("SMS feature ignored");
            }
            SmsManager manager = SMSCommandExecutor.managerForSubscription(context, 7);
            if (manager.getSubscriptionId() != 7) throw new AssertionError("wrong SIM on API " + sdk);
            manager = SMSCommandExecutor.managerForSubscription(new Context(), 9);
            if (manager.getSubscriptionId() != 9) throw new AssertionError("null-service fallback lost SIM");
        }
        for (String result : new String[]{"unavailable", "error:no_context", "error:no_service", "error:prepare:NullPointerException"}) {
            if (!SMSPrivilegedResult.mayFallback(result)) throw new AssertionError("safe prepare failure blocked");
        }
        for (String result : new String[]{"error:send_unknown:NullPointerException", "error:timeout", "error:no_result",
                "error:NullPointerException", "error:remote", "error:root", "error:permission", "", null}) {
            if (SMSPrivilegedResult.mayFallback(result)) throw new AssertionError("ambiguous send would be repeated");
        }
        // A post-dispatch exception is not success, but independent system callbacks
        // can confirm the one attempted send. Partial/duplicate callbacks cannot.
        SMSConfirmation receipt = new SMSConfirmation(2);
        receipt.record(0, -1);
        receipt.record(0, -1);
        receipt.record(9, -1);
        String partial = SMSPrivilegedResult.confirmed(receipt.await(1), 2);
        if (!partial.equals("error:send_unknown:callback_timeout") || SMSPrivilegedResult.mayFallback(partial))
            throw new AssertionError("partial/duplicate receipt must not succeed or resend");
        receipt.record(1, -1);
        if (!SMSPrivilegedResult.confirmed(receipt.await(1), 2).equals("ok:2"))
            throw new AssertionError("all sent callbacks must reconcile the original attempt");
        SMSConfirmation rejected = new SMSConfirmation(2);
        rejected.record(0, 4);
        String failure = SMSPrivilegedResult.confirmed(rejected.await(1), 2);
        if (!failure.equals("error:sent:4") || SMSPrivilegedResult.mayFallback(failure))
            throw new AssertionError("modem rejection must not be treated as success or repeated");
        if (!SMSPrivilegedResult.failureMessage(failure).startsWith("系统短信发送失败"))
            throw new AssertionError("known failure must differ from unknown status");
        // Android 14 firmware with working SMS but no split messaging feature.
        Build.VERSION.SDK_INT = 34;
        Context sendContext = new Context();
        sendContext.grant("android.permission.SEND_SMS");
        sendContext.getPackageManager().features.add("android.hardware.telephony");
        TelephonyManager phone = new TelephonyManager();
        sendContext.setSystemService(TelephonyManager.class, phone);
        int[] privilegedCalls = {0};
        SMSCommandExecutor.setRootSender((n,b,s) -> RootSMSPreflight.check(() -> {
            throw new java.io.IOException("no su on this phone");
        }, 1));
        SMSCommandExecutor.setPrivilegedSender((n,b,s) -> { privilegedCalls[0]++; return "ok:1"; });
        var command = new AgentCommand("fixture", "send_sms", "", "10086", "synthetic", "");
        if (SMSCommandExecutor.execute(sendContext, command).success() || privilegedCalls[0] != 0)
            throw new AssertionError("data-only device reached SMS sender");
        // GSM/CDMA radio features alone must never imply SMS capability: the
        // TelephonyManager probe stays authoritative.
        sendContext.getPackageManager().features.add("android.hardware.telephony.gsm");
        sendContext.getPackageManager().features.add("android.hardware.telephony.cdma");
        if (SMSCommandExecutor.supportsSystemSMS(sendContext))
            throw new AssertionError("radio features must not imply SMS capability");
        phone.smsCapable = true;
        int[] history={0};
        SMSCommandExecutor.setSuccessObserver((sentCommand,sub,started)->{history[0]++;if(sub<0||started<=0)throw new AssertionError("lost actual SIM/history time");});
        if (!SMSCommandExecutor.execute(sendContext, command).success())
            throw new AssertionError("VoWLAN/cloud shared executor blocked before dispatch");
        if (!SMSCommandExecutor.sendFromVoBLE(sendContext,"fixture2","10086","synthetic","").equals("ok:1"))
            throw new AssertionError("VoBLE adapter blocked before dispatch");
        if (privilegedCalls[0] != 2) throw new AssertionError("fallback was not exactly once per intent");
        if(history[0]!=2)throw new AssertionError("confirmed remote sends missing native history hook");
        SMSCommandExecutor.setSuccessObserver((sentCommand,sub,started)->{throw new IllegalStateException("provider unavailable");});
        if(!SMSCommandExecutor.execute(sendContext,command).success())throw new AssertionError("history failure changed sent receipt");
        if(privilegedCalls[0]!=3)throw new AssertionError("history failure caused a resend");
        SMSCommandExecutor.setRootSender((n,b,s) -> "error:send_unknown:IOException");
        if (SMSCommandExecutor.execute(sendContext, command).success()) throw new AssertionError("unknown falsely accepted");
        SMSCommandExecutor.sendFromVoBLE(sendContext,"fixture3","10086","synthetic","");
        if (privilegedCalls[0] != 3) throw new AssertionError("ambiguous send retried on another sender");
        SMSCommandExecutor.setSuccessObserver(null);
        SMSCommandExecutor.setRootSender(null);
        SMSCommandExecutor.setPrivilegedSender(null);
        for (int sdk : new int[]{34, 35, 36}) {
            Build.VERSION.SDK_INT = sdk;
            explicitAccountNeverFallsBack(sendContext);
        }
        System.out.println("SMSCompatibilityTests passed (API 29–37, explicit SIM 2, shared executor and VoBLE fallback, no SMS sent)");
    }

    private static void explicitAccountNeverFallsBack(Context context) {
        context.grant(android.Manifest.permission.READ_PHONE_STATE);
        var component = new android.content.ComponentName("phone", "ConnectionService");
        var one = new android.telecom.PhoneAccountHandle(component, "one");
        var two = new android.telecom.PhoneAccountHandle(component, "two");
        var telecom = new android.telecom.TelecomManager();
        telecom.enabled = java.util.List.of(one, two);
        for (var handle : telecom.enabled) telecom.accounts.put(handle, new android.telecom.PhoneAccount(
                handle, "Carrier", android.telecom.PhoneAccount.CAPABILITY_SIM_SUBSCRIPTION));
        context.setSystemService(android.telecom.TelecomManager.class, telecom);
        var dualSim = new TelephonyManager() {
            @Override public int getSubscriptionId(android.telecom.PhoneAccountHandle handle) {
                return handle.equals(one) ? 7 : 73;
            }
        };
        dualSim.smsCapable = Build.VERSION.SDK_INT < 35;
        dualSim.deviceSmsCapable = Build.VERSION.SDK_INT >= 35;
        context.setSystemService(TelephonyManager.class, dualSim);
        String key = DefaultCallAccount.snapshot(context).accounts().get(1).key();
        var command = new AgentCommand("fixture4", "send_sms", "", "10086", "synthetic", key);
        java.util.List<Integer> attempts = new java.util.ArrayList<>();
        SMSCommandExecutor.setRootSender((n,b,s) -> { attempts.add(s); return "unavailable"; });
        SMSCommandExecutor.setPrivilegedSender((n,b,s) -> { attempts.add(s); return "ok:1"; });
        try {
            if (!SMSCommandExecutor.execute(context, command).success()
                    || !SMSCommandExecutor.sendFromVoBLE(context, "fixture5", "10086", "synthetic", key).equals("ok:1"))
                throw new AssertionError("explicit SIM 2 unavailable");
            telecom.enabled = java.util.List.of(one);
            if (SMSCommandExecutor.execute(context, command).success()) throw new AssertionError("removed SIM dispatched");
            telecom.enabled = java.util.List.of(two, two);
            if (SMSCommandExecutor.execute(context, command).success()) throw new AssertionError("duplicate SIM dispatched");
            if (!attempts.equals(java.util.List.of(73, 73, 73, 73))) throw new AssertionError("wrong subscription " + attempts);
        } finally {
            SMSCommandExecutor.setRootSender(null);
            SMSCommandExecutor.setPrivilegedSender(null);
        }
    }
}
