package com.airsim.phonecontrol;

import android.Manifest;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Bundle;
import android.telecom.PhoneAccountHandle;
import android.telecom.PhoneAccount;
import android.telecom.TelecomManager;
import android.telephony.SubscriptionInfo;
import android.telephony.SubscriptionManager;
import android.telephony.TelephonyManager;
import java.util.ArrayList;
import java.util.List;

/** App-local outgoing account preference; never changes the system default. */
public final class DefaultCallAccount {
    public record Account(String key, String label, String number, PhoneAccountHandle handle,
                          int slotIndex, int subscriptionId, String carrierName,
                          boolean embedded, boolean defaultVoice, boolean defaultSms) {
        public Account(String key, String label, String number, PhoneAccountHandle handle) {
            this(key, label, number, handle, -1, -1, "", false, false, false);
        }
    }
    public record Snapshot(List<Account> accounts, String error) {}
    interface SubscriptionResolver { int resolve(String accountKey); }
    /** Metadata for the exact enabled account, read by the already-authorized service. */
    record SIMMetadata(int subscriptionId, int slotIndex, String carrierName,
                       boolean embedded, boolean defaultVoice) {
        boolean valid() { return validSubscription(subscriptionId) && slotIndex >= 0 && slotIndex < 8; }
    }
    interface MetadataResolver { SIMMetadata resolve(String accountKey); }
    private static volatile MetadataResolver metadataResolver;
    static void setMetadataResolver(MetadataResolver resolver) { metadataResolver = resolver; }
    private static volatile SubscriptionResolver subscriptionResolver;
    static void setSubscriptionResolver(SubscriptionResolver resolver) { subscriptionResolver = resolver; }
    private static final String SYSTEM = "跟随系统默认";
    private DefaultCallAccount() {}

    private static SharedPreferences preferences(Context context) {
        return context.getSharedPreferences("default_call_account", Context.MODE_PRIVATE);
    }

    public static Snapshot snapshot(Context context) {
        if (context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE)
                != PackageManager.PERMISSION_GRANTED) {
            return new Snapshot(List.of(), "请授权电话状态权限后选择通话卡");
        }
        try {
            TelecomManager telecom = context.getSystemService(TelecomManager.class);
            if (telecom == null) return new Snapshot(List.of(), "系统电话服务不可用");
            List<Account> accounts = new ArrayList<>();
            for (PhoneAccountHandle handle : telecom.getCallCapablePhoneAccounts()) {
                PhoneAccount account = telecom.getPhoneAccount(handle);
                if (account == null || !account.hasCapabilities(PhoneAccount.CAPABILITY_SIM_SUBSCRIPTION)) continue;
                String label = account.getLabel() == null ? "蜂窝通话卡" : account.getLabel().toString();
                String number = "";
                int slotIndex = -1;
                int subscriptionId = -1;
                String carrierName = "";
                boolean embedded = false;
                boolean defaultVoice = false;
                boolean defaultSms = false;
                String key = handle.getComponentName().flattenToString() + "\n"
                        + handle.getId() + "\n" + handle.getUserHandle();
                // Metadata is optional. Never infer subscription IDs from opaque Telecom IDs.
                try {
                    TelephonyManager telephony = context.getSystemService(TelephonyManager.class);
                    SubscriptionManager subscriptions = context.getSystemService(SubscriptionManager.class);
                    subscriptionId = subscriptionForAccount(telephony, handle);
                    SubscriptionResolver resolver = subscriptionResolver;
                    if (subscriptionId < 0 && resolver != null) subscriptionId = resolver.resolve(key);
                    if (!validSubscription(subscriptionId)) subscriptionId = -1;
                    if (subscriptions != null && subscriptionId >= 0) {
                        SubscriptionInfo info = subscriptions.getActiveSubscriptionInfo(subscriptionId);
                        if (info != null && info.getSubscriptionId() != subscriptionId) {
                            // A vendor returning the default line for a scoped lookup
                            // must not turn that line into this account's SMS route.
                            info = null;
                            subscriptionId = -1;
                        }
                        if (info != null) {
                            slotIndex = info.getSimSlotIndex();
                            if (slotIndex < 0 || slotIndex >= 8) slotIndex = -1;
                            embedded = info.isEmbedded();
                            CharSequence carrier = info.getCarrierName();
                            carrierName = carrier == null ? "" : carrier.toString();
                            String slot = slotIndex >= 0 ? " " + (slotIndex + 1) : "";
                            label = (embedded ? "eSIM" : "SIM") + slot + " · "
                                    + (carrierName.isEmpty() ? label : carrierName);
                            defaultVoice = subscriptionId == SubscriptionManager.getDefaultVoiceSubscriptionId();
                            // Resolved by SimSlotJson (Android-only) without
                            // pulling SmsManager into the JVM core test classpath.
                            defaultSms = false;
                            if (context.checkSelfPermission(Manifest.permission.READ_PHONE_NUMBERS)
                                    == PackageManager.PERMISSION_GRANTED) {
                                number = Build.VERSION.SDK_INT >= 33
                                        ? subscriptions.getPhoneNumber(subscriptionId) : info.getNumber();
                            }
                        }
                    }
                } catch (RuntimeException ignored) {
                    // A missing number or OEM metadata restriction must not block an enabled account.
                }
                // On some MIUI builds the app can resolve subId but cannot read its
                // SubscriptionInfo. The privileged service must return the slot too,
                // not just the same subId that the app already knows.
                if (slotIndex < 0 || slotIndex >= 8) {
                    MetadataResolver resolver = metadataResolver;
                    try {
                        SIMMetadata metadata = resolver == null ? null : resolver.resolve(key);
                        if (metadata != null && metadata.valid()
                                && (subscriptionId < 0 || subscriptionId == metadata.subscriptionId())) {
                            subscriptionId = metadata.subscriptionId();
                            slotIndex = metadata.slotIndex();
                            carrierName = metadata.carrierName() == null ? "" : metadata.carrierName();
                            embedded = metadata.embedded();
                            defaultVoice = metadata.defaultVoice();
                            label = (embedded ? "eSIM " : "SIM ") + (slotIndex + 1) + " · "
                                    + (carrierName.isEmpty() ? label : carrierName);
                        }
                    } catch (RuntimeException ignored) {
                        // Keep the exact Telecom account usable without inventing a slot.
                    }
                }
                if (context.checkSelfPermission(Manifest.permission.READ_PHONE_NUMBERS)
                        == PackageManager.PERMISSION_GRANTED && (number == null || number.trim().isEmpty())) {
                    // Telecom can expose this exact SIM's number even when the OEM
                    // subscription service is unavailable. Never infer a subscription
                    // from the opaque handle, slot order or another card's number.
                    number = accountNumber(account);
                    if (number.isEmpty()) number = scopedNumber(context, subscriptionId);
                }
                accounts.add(new Account(key, label, number == null ? "" : number, handle,
                        slotIndex, subscriptionId, carrierName, embedded, defaultVoice, defaultSms));
            }
            return new Snapshot(List.copyOf(accounts), "");
        } catch (RuntimeException error) {
            return new Snapshot(List.of(), "无法读取通话卡，请检查电话状态权限及系统设置");
        }
    }

    static boolean validSubscription(int id) {
        // Android DEFAULT_SUBSCRIPTION_ID is a routing request, never a specific SIM.
        return id >= 0 && id < Integer.MAX_VALUE;
    }

    private static int subscriptionForAccount(TelephonyManager telephony, PhoneAccountHandle handle) {
        if (telephony == null) return -1;
        if (Build.VERSION.SDK_INT >= 30) {
            try {
                int id = telephony.getSubscriptionId(handle);
                if (validSubscription(id)) return id;
            } catch (RuntimeException ignored) {
                // Some OEMs fail the direct lookup while exact-account scoping works.
            }
        }
        try {
            TelephonyManager scoped = telephony.createForPhoneAccountHandle(handle);
            if (scoped == null) return -1;
            int id = Integer.parseInt(scoped.getNetworkSpecifier());
            return validSubscription(id) ? id : -1;
        } catch (RuntimeException ignored) { return -1; }
    }

    /** Never replace an explicit SMS SIM with a default or another enabled card. */
    static int smsSubscription(Snapshot snapshot, String key) {
        if (!snapshot.error().isEmpty()) throw new IllegalStateException(snapshot.error());
        String ambiguous = "系统返回的短信卡信息有冲突，请刷新卡槽后重新选择";
        Account selected = null;
        for (Account account : snapshot.accounts()) {
            if (!key.equals(account.key())) continue;
            if (selected != null) throw new IllegalStateException(ambiguous);
            selected = account;
        }
        if (selected == null) throw new IllegalStateException("所选短信卡槽已关闭或移除，请刷新卡槽后重新选择");
        if (!validSubscription(selected.subscriptionId())) {
            throw new IllegalStateException("所选短信卡仍存在，但系统未提供短信订阅信息；请检查安卓电话权限与 SIM 状态后重试");
        }
        for (Account account : snapshot.accounts()) {
            if (account != selected && account.subscriptionId() == selected.subscriptionId())
                throw new IllegalStateException(ambiguous);
        }
        return selected.subscriptionId();
    }

    private static String accountNumber(PhoneAccount account) {
        try {
            String number = telephoneAddress(account.getSubscriptionAddress());
            return number.isEmpty() ? telephoneAddress(account.getAddress()) : number;
        } catch (RuntimeException ignored) { return ""; }
    }

    private static String telephoneAddress(android.net.Uri address) {
        if (address == null || !"tel".equalsIgnoreCase(address.getScheme())) return "";
        String value = address.getSchemeSpecificPart();
        return value == null ? "" : value.trim();
    }

    static String scopedNumber(Context context, int subscriptionId) {
        if (subscriptionId < 0 || context.checkSelfPermission(Manifest.permission.READ_PHONE_NUMBERS)
                != PackageManager.PERMISSION_GRANTED) return "";
        try {
            TelephonyManager manager = context.getSystemService(TelephonyManager.class);
            if (manager == null) return "";
            TelephonyManager scoped = manager.createForSubscriptionId(subscriptionId);
            String value = scoped == null ? null : scoped.getLine1Number();
            return value == null ? "" : value.trim();
        } catch (RuntimeException ignored) { return ""; }
    }

    public static int slotIndex(Context context, PhoneAccountHandle handle) {
        if (handle == null) return -1;
        Snapshot snapshot = snapshot(context);
        if (!snapshot.error().isEmpty()) return -1;
        for (Account account : snapshot.accounts()) {
            if (handle.equals(account.handle())) return account.slotIndex();
        }
        return -1;
    }

    public static String selectedKey(Context context) {
        return preferences(context).getString("key", "");
    }
    public static String selectedLabel(Context context) {
        return selectedKey(context).isEmpty() ? SYSTEM : preferences(context).getString("label", "蜂窝通话卡");
    }
    public static void select(Context context, Account account) {
        preferences(context).edit().putString("key", account.key()).putString("label", account.label()).apply();
    }
    public static void followSystem(Context context) {
        preferences(context).edit().putString("key", "").putString("label", SYSTEM).apply();
    }
    public static Bundle dialExtras(Context context) {
        return dialExtras(context, "");
    }

    /** Optional per-call override from the paired iPhone; empty keeps the app default. */
    public static Bundle dialExtras(Context context, String overrideKey) {
        Bundle extras = new Bundle();
        String key = overrideKey == null ? "" : overrideKey.trim();
        if (key.isEmpty()) key = selectedKey(context);
        if (key.isEmpty()) return extras;
        Snapshot snapshot = snapshot(context);
        if (!snapshot.error().isEmpty()) throw new IllegalStateException(snapshot.error());
        for (Account account : snapshot.accounts()) {
            if (key.equals(account.key())) {
                extras.putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, account.handle());
                return extras;
            }
        }
        throw new IllegalStateException("所选通话卡已关闭或移除，请在 iPhone 上重新选择");
    }


}
