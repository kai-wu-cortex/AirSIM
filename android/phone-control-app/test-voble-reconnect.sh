#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OUT="$ROOT/build/voble-reconnect-tests"
TASK_JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home}
CRYPTO_JAR=$(sh "$ROOT/crypto-dependency.sh")
mkdir -p "$OUT"
"$TASK_JAVA_HOME/bin/javac" --release 17 -cp "$CRYPTO_JAR" -d "$OUT" \
  "$ROOT/src/com/airsim/phonecontrol/PairingCrypto.java" \
  "$ROOT/src/com/airsim/phonecontrol/voble/VoBLECredentialStore.java" \
  "$ROOT/src/com/airsim/phonecontrol/voble/VoBLEPairingManager.java" \
  "$ROOT/src/com/airsim/phonecontrol/voble/VoBLEReplayWindow.java" \
  "$ROOT/test/android/content/SharedPreferences.java" \
  "$ROOT/test/com/airsim/phonecontrol/VoBLEReconnectCredentialTests.java"
"$TASK_JAVA_HOME/bin/java" -cp "$OUT:$CRYPTO_JAR" com.airsim.phonecontrol.VoBLEReconnectCredentialTests
