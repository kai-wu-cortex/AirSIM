#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home}
OUT="$ROOT/build/nearby-pairing-test"
mkdir -p "$OUT"
"$JAVA_HOME/bin/javac" --release 17 -encoding UTF-8 -d "$OUT" \
    "$ROOT/src/com/airsim/phonecontrol/NearbyPairingPacket.java" \
    "$ROOT/test/nearby/com/airsim/phonecontrol/NearbyPairingPacketTests.java"
"$JAVA_HOME/bin/java" -cp "$OUT" com.airsim.phonecontrol.NearbyPairingPacketTests

CRYPTO_JAR=$(sh "$ROOT/crypto-dependency.sh")
"$JAVA_HOME/bin/javac" --release 17 -encoding UTF-8 -cp "$CRYPTO_JAR" -d "$OUT" \
    "$ROOT/src/com/airsim/phonecontrol/PairingCrypto.java" \
    "$ROOT/src/com/airsim/phonecontrol/NearbyPairingApproval.java" \
    "$ROOT/test/nearby/com/airsim/phonecontrol/NearbyPairingApprovalTests.java"
"$JAVA_HOME/bin/java" -cp "$OUT:$CRYPTO_JAR" com.airsim.phonecontrol.NearbyPairingApprovalTests
