#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
BASE="$ROOT/build/jvm-test"
OUT="$BASE/hangup-guard"
TASK_JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home}
SDK=${ANDROID_SDK_ROOT:-/opt/homebrew/share/android-commandlinetools}
ANDROID_JAR="$SDK/platforms/android-35/android.jar"
BUILT="$ROOT/../../android-standalone/build/android/classes"
mkdir -p "$OUT"
"$TASK_JAVA_HOME/bin/javac" --release 17 -cp "$BASE:$BUILT:$ANDROID_JAR" -d "$OUT" \
  "$ROOT/test/hangup/android/os/Handler.java" \
  "$ROOT/src/com/airsim/phonecontrol/CallRepository.java" \
  "$ROOT/src/com/airsim/phonecontrol/RemoteCallHangupGuard.java" \
  "$ROOT/src/com/airsim/phonecontrol/RemoteCallAudioScope.java" \
  "$ROOT/src/com/airsim/phonecontrol/DirectCallOwnership.java" \
  "$ROOT/test/hangup/com/airsim/phonecontrol/RemoteCallHangupGuardTests.java"
"$TASK_JAVA_HOME/bin/java" -cp "$OUT:$BASE:$BUILT:$ANDROID_JAR" com.airsim.phonecontrol.RemoteCallHangupGuardTests
