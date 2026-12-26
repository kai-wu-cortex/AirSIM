#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OUT="$ROOT/build/local-discovery-test-portable"
JAVA_HOME=${JAVA_HOME:?Set JAVA_HOME to JDK17 or newer}
mkdir -p "$OUT"
CRYPTO_JAR=$(sh "$ROOT/crypto-dependency.sh")
CP="$OUT:$CRYPTO_JAR"
if command -v cygpath >/dev/null 2>&1; then
  CRYPTO_JAR=$(cygpath -m "$CRYPTO_JAR")
  CP="$(cygpath -m "$OUT");$CRYPTO_JAR"
fi
find "$ROOT/test/local-discovery" -name '*.java' > "$OUT/sources.txt"
for name in PairingDiscoveryPublisher PairingSession PairingCrypto DiscoveryMulticastLease HotspotDiscoveryPublisher DirectGatewayRoutes VoWLANAuth VoWLANListenerPlan VoWLANGatewaySet VoWLANNetworkPolicy PrivateNetworkPolicy; do
  printf '%s\n' "$ROOT/src/com/airsim/phonecontrol/$name.java" >> "$OUT/sources.txt"
done
while IFS= read -r source; do
  if command -v cygpath >/dev/null 2>&1; then source=$(cygpath -m "$source"); fi
  printf '"%s"\n' "$source"
done < "$OUT/sources.txt" > "$OUT/sources.args"
"$JAVA_HOME/bin/javac" -encoding UTF-8 --release 17 -cp "$CRYPTO_JAR" -d "$OUT" "@$OUT/sources.args"
"$JAVA_HOME/bin/java" -cp "$CP" com.airsim.phonecontrol.LocalDiscoveryTests
"$JAVA_HOME/bin/java" -cp "$CP" com.airsim.phonecontrol.DiscoveryMulticastLeaseTests
"$JAVA_HOME/bin/java" -cp "$CP" com.airsim.phonecontrol.PairingDiscoveryTests
