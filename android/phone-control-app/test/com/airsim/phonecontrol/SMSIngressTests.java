package com.airsim.phonecontrol;

import android.Manifest;
import android.content.Context;
import android.os.Build;
import android.os.Bundle;
import android.telephony.SubscriptionInfo;
import android.telephony.SubscriptionManager;
import java.util.List;
import org.json.JSONObject;

public final class SMSIngressTests {
    private static int checks;

    public static void main(String[] args) throws Exception {
        Context app = new Context();
        app.grant(Manifest.permission.READ_PHONE_STATE);
        app.grant(Manifest.permission.READ_PHONE_NUMBERS);
        SubscriptionManager manager = new SubscriptionManager();
        app.setSystemService(SubscriptionManager.class, manager);
        SubscriptionInfo first = sim(1, 0, "+12025550101");
        SubscriptionInfo second = sim(42, 1, "+86 138 0000 0002");
        manager.active = List.of(second, first);
        SubscriptionManager.slots.put(1, 0);
        SubscriptionManager.slots.put(42, 1);
        SubscriptionManager.slots.put(Integer.MAX_VALUE, 0); // would resolve to the outgoing default
        SubscriptionManager.slots.put(0, 0);
        String official = "android.telephony.extra.SUBSCRIPTION_INDEX";
        String slot = "android.telephony.extra.SLOT_INDEX";

        check(SMSNotificationFallback.lineNumberKey("+123456").isEmpty(), "prefix is not a digit");
        check(SMSNotificationFallback.lineNumberKey("123456789012345678901").isEmpty(), "oversize line");
        check(SMSNotificationFallback.lineNumberKey("+1 (202) 555-0102").equals("+12025550102"),
                "full international numbers match the iPhone key");
        unknown(app, null);
        unknown(app, extras("subscription", 1, "sub_id", 42, "slot", 1));
        unknown(app, extras(official, 1, slot, 1));
        unknown(app, extras("slot_id", 0, "simSlotIndex", 1));
        unknown(app, extras("subscription", Integer.MAX_VALUE));
        unknown(app, extras("sub_id", 0, "slot", 0)); // inactive ID despite the static map
        unknown(app, extras("sub_id", 7, "slot", 1)); // outgoing default is not active here
        unknown(app, extras("sub_id", 1.1, "slot", -1, "sim_slot", 8, "subscription", 4294967297L));
        unknown(app, extras("sub_id", "NaN", "slot", "0.1", "subscription", -1));
        unknown(app, extras("address", "+12025550101", "number", "+12025550101", "sim", 0));
        unknown(app, extras("recipient_number", "0002"));
        unknown(app, extras("simNumber", "13800000002", "line1_number", "+12025550101"));
        unknown(app, extras("subscription", 1, "simNumber", "13800000002"));
        unknown(app, extras("slot", 0, "recipientNumber", "13800000002"));
        check(LocalSubscriptions.incoming(app, -1).slot().isEmpty(), "missing provider subscription");
        check(LocalSubscriptions.incoming(app, Integer.MAX_VALUE).slot().isEmpty(), "default provider subscription");

        var received = LocalSubscriptions.incoming(app, extras(official, 42L, "subId", " 42 ", slot, 1));
        check(received.slot().equals("SIM 2") && received.subscriptionId() == 42, "nonconsecutive subscription IDs");
        JSONObject event = received.event("e", "d", "10086", "balance", "time");
        check(event.getString("sim_number").equals("+8613800000002")
                && event.getString("sim_carrier").equals("Carrier")
                && event.getInt("sim_sub_id") == 42 && event.getString("sim_slot").equals("SIM 2")
                && event.getString("sender").equals("10086"), "sender and receiving line remain distinct");
        check(LocalSubscriptions.incoming(app, 42).equals(received), "provider and broadcast agree");
        check(LocalSubscriptions.incoming(app, extras("sim_slot", "1")).equals(received), "explicit OEM slot");
        check(LocalSubscriptions.incoming(app, extras("subscription", -1, "subscriptionId", "42")).equals(received),
                "absent sentinel does not mask a valid field");
        check(LocalSubscriptions.incoming(app, extras("line1Number", "13800000002")).equals(received),
                "unique verified local number");
        check(LocalSubscriptions.incoming(app, extras("subscription_id", "1")).slot().equals("SIM 1"),
                "numeric subscription is not a slot");
        second.number = "+12025550101";
        unknown(app, extras("line1Number", "+12025550101"));
        second.number = "+86 138 0000 0002";
        manager.active = List.of(second, sim(77, 1, "5550103"));
        unknown(app, extras("simSlot", 1));
        manager.active = List.of(second);
        unknown(app, extras());
        unknown(app, extras("slotId", 0));
        check(LocalSubscriptions.incoming(app, extras("slotId", "1")).equals(received), "SIM 2 alone stays SIM 2");
        SubscriptionManager.slots.put(42, 0);
        unknown(app, extras("subscription", 42)); // stale mapping after a SIM change
        SubscriptionManager.slots.clear();
        Build.VERSION.SDK_INT = 29;
        check(LocalSubscriptions.incoming(app, 42).equals(received), "active info available without static slot map");
        app.revoke(Manifest.permission.READ_PHONE_NUMBERS);
        int reads = manager.numberReadCount;
        Build.VERSION.SDK_INT = 35;
        var restricted = LocalSubscriptions.incoming(app, 42);
        check(restricted.slot().equals("SIM 2") && restricted.number().isEmpty()
                && manager.numberReadCount == reads, "phone number permission is optional");
        unknown(app, extras("sim_number", "13800000002"));
        app.setSystemService(SubscriptionManager.class, new SubscriptionManager() {
            @Override public List<SubscriptionInfo> getActiveSubscriptionInfoList() {
                throw new SecurityException("not allowed");
            }
        });
        SubscriptionManager.slotLookupDenied = true;
        check(LocalSubscriptions.incoming(app, 42).slot().isEmpty(), "no permissions means no inferred slot");
        check(LocalSubscriptions.incoming(app, extras("slot", 1)).slot().equals("SIM 2"),
                "explicit slot remains usable when subscription access is denied");
        System.out.println("Incoming SMS SIM resolution tests passed: " + checks + " checks");
    }

    private static SubscriptionInfo sim(int id, int slot, String number) {
        SubscriptionInfo info = new SubscriptionInfo();
        info.subscriptionId = id;
        info.slot = slot;
        info.number = number;
        return info;
    }

    private static Bundle extras(Object... fields) {
        Bundle bundle = new Bundle();
        for (int i = 0; i < fields.length; i += 2) bundle.putParcelable((String) fields[i], fields[i + 1]);
        return bundle;
    }

    private static void unknown(Context context, Bundle extras) throws Exception {
        var result = LocalSubscriptions.incoming(context, extras);
        JSONObject event = result.event("e", "d", "10010", "test", "time");
        check(result.subscriptionId() == -1 && event.getString("sim_slot").isEmpty()
                && !event.has("sim_number") && !event.has("sim_carrier") && !event.has("sim_sub_id"),
                "conflicting/unverified data must stay unattributed at check " + (checks + 1));
    }

    private static void check(boolean success, String message) {
        if (!success) throw new AssertionError(message);
        checks++;
    }
}
