#!/usr/bin/env python3
import sys
import xml.etree.ElementTree as ET


ANDROID = "{http://schemas.android.com/apk/res/android}"
root = ET.fromstring(sys.stdin.read())

def component_name(item):
    name = item.get(ANDROID + "name", "")
    if name.startswith("."):
        return root.get("package", "") + name
    if "." not in name:
        return root.get("package", "") + "." + name
    return name

permissions = {
    item.get(ANDROID + "name") for item in root.findall("uses-permission")
}
if "android.permission.USE_FULL_SCREEN_INTENT" not in permissions:
    print("FAIL: built Standalone APK cannot request a full-screen incoming-call UI", file=sys.stderr)
    sys.exit(1)

if "android.permission.MANAGE_ONGOING_CALLS" not in permissions:
    sys.exit("FAIL: background call management permission missing")

for service, ui, enabled in (("AirSIMInCallService", "true", "true"),
                             ("BackgroundInCallService", "false", "false")):
    node = next(item for item in root.findall("./application/service")
                if component_name(item) == "com.airsim.phonecontrol." + service)
    metadata = {item.get(ANDROID + "name"): item.get(ANDROID + "value")
                for item in node.findall("meta-data")}
    actions = {item.get(ANDROID + "name") for item in node.findall("intent-filter/action")}
    if (node.get(ANDROID + "enabled", "true") != enabled
            or node.get(ANDROID + "exported") != "true"
            or node.get(ANDROID + "permission") != "android.permission.BIND_INCALL_SERVICE"
            or "android.telecom.InCallService" not in actions
            or metadata.get("android.telecom.IN_CALL_SERVICE_UI") != ui
            or metadata.get("android.telecom.IN_CALL_SERVICE_RINGING") != "false"):
        sys.exit("FAIL: incorrect Telecom service configuration for " + service)

call_activity = next((item for item in root.findall("./application/activity")
    if component_name(item) == "com.airsim.phonecontrol.CallScreenActivity"), None)
if (call_activity is None
        or call_activity.get(ANDROID + "exported") != "false"
        or call_activity.get(ANDROID + "showWhenLocked") != "true"
        or call_activity.get(ANDROID + "turnScreenOn") != "true"):
    print("FAIL: built Standalone APK lacks a private lock-screen call UI", file=sys.stderr)
    sys.exit(1)

action_receiver = next((item for item in root.findall("./application/receiver")
    if component_name(item) == "com.airsim.phonecontrol.CallNotificationActionReceiver"), None)
if action_receiver is None or action_receiver.get(ANDROID + "exported") != "false":
    print("FAIL: built Standalone APK lacks a private call-action receiver", file=sys.stderr)
    sys.exit(1)

for activity in root.findall("./application/activity"):
    if component_name(activity) != "com.airsim.phonecontrol.MainActivity":
        continue
    for intent_filter in activity.findall("intent-filter"):
        actions = {item.get(ANDROID + "name") for item in intent_filter.findall("action")}
        categories = {item.get(ANDROID + "name") for item in intent_filter.findall("category")}
        if ("android.intent.action.DIAL" in actions
                and "android.intent.category.DEFAULT" in categories
                and not intent_filter.findall("data")):
            sys.exit(0)

print("FAIL: built Standalone APK lacks the generic ACTION_DIAL filter required for ROLE_DIALER", file=sys.stderr)
sys.exit(1)
