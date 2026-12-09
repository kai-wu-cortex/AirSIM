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
 "$ROOT/src/com/airsim/phonecontrol/SMSPayloadPolicy.java" "$ROOT/src/com/airsim/phonecontrol/LocalMessagingPolicy.java" "$ROOT/src/com/airsim/phonecontrol/LocalSMSReceiptState.java" \
 "$ROOT/src/com/airsim/phonecontrol/LocalPhonePresentation.java" "$ROOT/src/com/airsim/phonecontrol/LocalPhoneStore.java" \
 "$ROOT/test/com/airsim/phonecontrol/LocalPhoneTests.java"
"$TASK_JAVA_HOME/bin/java" -cp "$OUT:$JSON" com.airsim.phonecontrol.LocalPhoneTests
