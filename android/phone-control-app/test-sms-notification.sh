#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OUT="$ROOT/build/sms-notification-tests"
TASK_JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home}
JSON_JAR="$ROOT/build/dependencies/json-20240303.jar"
mkdir -p "$OUT" "$ROOT/build/dependencies"
if [ ! -f "$JSON_JAR" ]; then
  curl -fsSL https://repo.maven.apache.org/maven2/org/json/json/20240303/json-20240303.jar -o "$JSON_JAR"
fi
test "$(shasum -a 256 "$JSON_JAR" | awk '{print $1}')" = 3cf6cd6892e32e2b4c1c39e0f52f5248a2f5b37646fdfbb79a66b46b618414ed
"$TASK_JAVA_HOME/bin/javac" --release 17 -cp "$JSON_JAR" -d "$OUT" \
  "$ROOT/test/sms-notification/android/content/Context.java" \
  "$ROOT/test/sms-notification/android/content/SharedPreferences.java" \
  "$ROOT/src/com/airsim/phonecontrol/RelayEgressGate.java" \
  "$ROOT/src/com/airsim/phonecontrol/SMSRecentDeliveryIDs.java" \
  "$ROOT/src/com/airsim/phonecontrol/SMSNotificationFallback.java" \
  "$ROOT/src/com/airsim/phonecontrol/StandaloneSMSStore.java" \
  "$ROOT/test/com/airsim/phonecontrol/SMSNotificationStoreTests.java"
"$TASK_JAVA_HOME/bin/java" -cp "$OUT:$JSON_JAR" com.airsim.phonecontrol.SMSNotificationStoreTests

"$TASK_JAVA_HOME/bin/javac" --release 17 -d "$OUT" \
  "$ROOT/src/com/airsim/phonecontrol/SMSNotificationFallback.java" \
  "$ROOT/src/com/airsim/phonecontrol/SMSNotificationRecovery.java" \
  "$ROOT/test/com/airsim/phonecontrol/SMSNotificationFallbackTests.java" \
  "$ROOT/test/com/airsim/phonecontrol/SMSNotificationRecoveryTests.java"
"$TASK_JAVA_HOME/bin/java" -cp "$OUT" com.airsim.phonecontrol.SMSNotificationFallbackTests
"$TASK_JAVA_HOME/bin/java" -cp "$OUT" com.airsim.phonecontrol.SMSNotificationRecoveryTests
