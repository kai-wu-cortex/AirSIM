#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OUT="$ROOT/build/pure-local-tests"
BASE="$ROOT/build/jvm-test"
BUILT="$ROOT/../../android-standalone/build/android/classes"
TASK_JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home}
SDK=${ANDROID_SDK_ROOT:-/opt/homebrew/share/android-commandlinetools}
ANDROID_JAR="$SDK/platforms/android-35/android.jar"
JSON_JAR="$ROOT/build/dependencies/json-20240303.jar"
# The standalone suite builds the real application and JVM Android fixtures first.
test -f "$BUILT/com/airsim/phonecontrol/BridgeApplication.class"
test -f "$BASE/android/content/Context.class"
sh "$ROOT/test-pure-local.sh"
CP="$JSON_JAR:$ANDROID_JAR:$OUT:$BUILT"
"$TASK_JAVA_HOME/bin/javac" --release 17 -cp "$CP" -d "$OUT" \
  "$ROOT/src/com/airsim/phonecontrol/FeedbackUploader.java" \
  "$ROOT/src/com/airsim/phonecontrol/NotificationForwarder.java" \
  "$ROOT/test/com/airsim/phonecontrol/PureLocalUploadEgressTests.java"
"$TASK_JAVA_HOME/bin/java" -ea -cp "$CP" com.airsim.phonecontrol.PureLocalUploadEgressTests
CP="$OUT:$JSON_JAR:$BASE:$BUILT:$ANDROID_JAR"
"$TASK_JAVA_HOME/bin/javac" --release 17 -cp "$CP" -d "$OUT" \
  "$ROOT/test/android/content/SharedPreferences.java" \
  "$ROOT/test/android/util/Base64.java" \
  "$ROOT/src/com/airsim/phonecontrol/VoWLANPairingStore.java" \
  "$ROOT/src/com/airsim/phonecontrol/PrivateRelaySetup.java" \
  "$ROOT/src/com/airsim/phonecontrol/E2EKeyStore.java" \
  "$ROOT/src/com/airsim/phonecontrol/PrivateRelayWire.java" \
  "$ROOT/src/com/airsim/phonecontrol/RelayRegistrationPayload.java" \
  "$ROOT/src/com/airsim/phonecontrol/RelayPathStatus.java" \
  "$ROOT/test/com/airsim/phonecontrol/RelayPathStatusTests.java" \
  "$ROOT/test/com/airsim/phonecontrol/PrivateRelaySetupTests.java" \
  "$ROOT/test/com/airsim/phonecontrol/PrivateRelayDockerPeer.java" \
  "$ROOT/src/com/airsim/phonecontrol/CloudSMSEvent.java" \
  "$ROOT/src/com/airsim/phonecontrol/E2ESMSCrypto.java" \
  "$ROOT/test/com/airsim/phonecontrol/VoWLANPairingStoreTests.java" \
  "$ROOT/src/com/airsim/phonecontrol/StandaloneAgentStore.java" \
  "$ROOT/src/com/airsim/phonecontrol/SMSNotificationFallback.java" \
  "$ROOT/src/com/airsim/phonecontrol/StandaloneSMSStore.java" \
  "$ROOT/src/com/airsim/phonecontrol/SMSRecentDeliveryIDs.java" \
  "$ROOT/test/com/airsim/phonecontrol/PureLocalSMSStoreTests.java" \
  "$ROOT/test/com/airsim/phonecontrol/PrivateRelayTests.java" \
  "$ROOT/test/com/airsim/phonecontrol/RegistrationE2EKeyTests.java"
"$TASK_JAVA_HOME/bin/java" -ea -cp "$CP" com.airsim.phonecontrol.PrivateRelayTests "$ROOT/../../docs/protocols/private-relay-v1-vectors.json"
"$TASK_JAVA_HOME/bin/java" -ea -cp "$CP" com.airsim.phonecontrol.PrivateRelaySetupTests
"$TASK_JAVA_HOME/bin/java" -ea -cp "$CP" com.airsim.phonecontrol.RelayPathStatusTests
"$TASK_JAVA_HOME/bin/java" -ea -cp "$CP" com.airsim.phonecontrol.PureLocalSMSStoreTests
"$TASK_JAVA_HOME/bin/java" -ea -cp "$CP" com.airsim.phonecontrol.RegistrationE2EKeyTests
"$TASK_JAVA_HOME/bin/javac" --release 17 -cp "$CP" -d "$OUT" \
  "$ROOT/test/owned-dial/com/airsim/phonecontrol/AirSIMInCallService.java"
CRYPTO_JAR=$(sh "$ROOT/crypto-dependency.sh")
"$TASK_JAVA_HOME/bin/java" -ea -cp "$CP:$CRYPTO_JAR" com.airsim.phonecontrol.VoWLANPairingStoreTests
