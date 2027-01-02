#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
TASK_JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home}
OUT="$ROOT/build/local-phone-tests"
JSON="$ROOT/build/dependencies/json-20240303.jar"
mkdir -p "$OUT" "$ROOT/build/dependencies"
if [ ! -f "$JSON" ]; then curl -fsSL https://repo.maven.apache.org/maven2/org/json/json/20240303/json-20240303.jar -o "$JSON"; fi
test "$(shasum -a 256 "$JSON" | awk '{print $1}')" = 3cf6cd6892e32e2b4c1c39e0f52f5248a2f5b37646fdfbb79a66b46b618414ed
"$TASK_JAVA_HOME/bin/javac" --release 17 -cp "$JSON" -d "$OUT" \
 "$ROOT/test/sms-notification/android/content/Context.java" "$ROOT/test/sms-notification/android/content/SharedPreferences.java" \
 "$ROOT/test/local-phone/android/content/BroadcastReceiver.java" "$ROOT/test/android/content/Intent.java" \
 "$ROOT/test/com/airsim/phonecontrol/BridgeLog.java" \
 "$ROOT/src/com/airsim/phonecontrol/LocalSMSResultReceiver.java" "$ROOT/src/com/airsim/phonecontrol/LocalMMSResultReceiver.java" \
 "$ROOT/test/com/airsim/phonecontrol/LocalSMSResultReceiverTests.java" \
 "$ROOT/src/com/airsim/phonecontrol/SMSPayloadPolicy.java" "$ROOT/src/com/airsim/phonecontrol/LocalMessagingPolicy.java" "$ROOT/src/com/airsim/phonecontrol/LocalSMSReceiptState.java" \
 "$ROOT/src/com/airsim/phonecontrol/LocalPhonePresentation.java" "$ROOT/src/com/airsim/phonecontrol/LocalPhoneStore.java" \
 "$ROOT/test/com/airsim/phonecontrol/LocalPhoneTests.java"
"$TASK_JAVA_HOME/bin/java" -cp "$OUT:$JSON" com.airsim.phonecontrol.LocalPhoneTests
"$TASK_JAVA_HOME/bin/java" -cp "$OUT:$JSON" com.airsim.phonecontrol.LocalSMSResultReceiverTests

# Compile against Android, then inject OEM AppOps and settings fixtures (no device or shell).
ANDROID_JAR="${ANDROID_SDK_ROOT:-/opt/homebrew/share/android-commandlinetools}/platforms/android-35/android.jar"
MIUI="$OUT/xiaomi-sms"
mkdir -p "$MIUI"
"$TASK_JAVA_HOME/bin/javac" --release 17 -cp "$ANDROID_JAR" -d "$MIUI" \
 "$ROOT/src/com/airsim/phonecontrol/NotificationSmsAppOps.java" \
 "$ROOT/src/com/airsim/phonecontrol/XiaomiSmsPermission.java" \
 "$ROOT/test/xiaomi-sms/com/airsim/phonecontrol/ShizukuBridgeManager.java"
"$TASK_JAVA_HOME/bin/javac" --release 17 -cp "$MIUI:$ANDROID_JAR" -d "$MIUI" \
 "$ROOT/test/android/os/Build.java" "$ROOT/test/android/net/Uri.java" \
 "$ROOT/test/privileged-sms/android/os/Process.java" "$ROOT"/test/privileged-sms/android/content/pm/*.java \
 "$ROOT"/test/xiaomi-sms/android/app/*.java "$ROOT"/test/xiaomi-sms/android/content/*.java \
 "$ROOT/test/com/airsim/phonecontrol/XiaomiSmsPermissionTests.java"
"$TASK_JAVA_HOME/bin/java" -cp "$MIUI:$ANDROID_JAR" com.airsim.phonecontrol.XiaomiSmsPermissionTests
