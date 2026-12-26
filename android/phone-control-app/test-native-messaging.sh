#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
TASK_JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home}
OUT="$ROOT/build/native-messaging-tests"
ANDROID_JAR="${ANDROID_SDK_ROOT:-/opt/homebrew/share/android-commandlinetools}/platforms/android-35/android.jar"
mkdir -p "$OUT"
find "$ROOT/src/com/google/android/mms" -name '*.java' | sed 's/.*/"&"/' > "$OUT/sources"
"$TASK_JAVA_HOME/bin/javac" --release 17 -cp "$ANDROID_JAR" -d "$OUT" @"$OUT/sources" "$ROOT/test/native-messaging/android/content/Context.java" "$ROOT/test/native-messaging/android/text/TextUtils.java" "$ROOT/test/android/util/Log.java" "$ROOT/src/com/airsim/phonecontrol/LocalMMSReceipt.java" "$ROOT/test/com/airsim/phonecontrol/NativeMMSTests.java"
"$TASK_JAVA_HOME/bin/java" -Xmx96m -cp "$OUT:$ANDROID_JAR" com.airsim.phonecontrol.NativeMMSTests
python3 "$ROOT/test-native-role-manifest.py"
