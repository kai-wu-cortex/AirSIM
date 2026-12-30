#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=$(mktemp -d -t airsim-private)
trap 'rm -rf "$OUT"' EXIT
# Test the production payload encoders on macOS without linking CallKit or opening a socket.
python3 - "$ROOT" "$OUT" <<'PY'
from pathlib import Path
import sys
root, out = map(Path, sys.argv[1:])
push=(root/'AirSIM/VoIPPushController.swift').read_text()
media=(root/'AirSIM/IPhoneCloudCallSession.swift').read_text()
(out/'Models.swift').write_text('import Foundation\nstruct NotificationForwardingConfig: Codable, Equatable, Sendable {}\n'+
    media[media.index('enum CloudMediaTransport:'):media.index('enum CloudMediaTransportNegotiator')]+
    push[push.index('enum APNsEnvironment {'):push.index('struct AgentPushStatus:')])
api=(root/'AirSIM/AirSIMAPI.swift').read_text()
(out/'Command.swift').write_text('import Foundation\nextension TestAndroidTransport {\n'+
    api[api.index('    func privateRelayCommand('):api.index('    func pushStatus()')]+ '}\n')
# Keep the real controller, model and HTTP client. Substitute the OS and
# phone boundaries, including credential storage, in the lifecycle executable.
controller=(root/'AirSIM/PrivateRelayController.swift').read_text()
(out/'Lifecycle.swift').write_text(controller.replace('import UIKit','import Combine').replace('import DeviceCheck',''))
keys=(root/'AirSIM/E2EKeyStore.swift').read_text()
profile=(root/'AirSIM/PrivateRelay.swift').read_text()
(out/'Profile.swift').write_text(keys[:keys.index('enum E2EKeyStoreError:')]+profile[:profile.index('enum PrivateRelayVault {')])
PY
swiftc -swift-version 5 -suppress-warnings -parse-as-library -o "$OUT/tests" "$OUT/Models.swift" \
  "$ROOT/AirSIM/E2EKeyStore.swift" "$ROOT/AirSIM/RelayEgressGate.swift" \
  "$ROOT/AirSIM/PrivateRelay.swift" "$ROOT/AirSIM/PrivateRelayClient.swift" \
  "$ROOT/AirSIM/PrivateRelayDeploymentPrompt.swift" "$ROOT/scripts/PrivateRelayChecks.swift"
"$OUT/tests" "$ROOT/../docs/protocols/private-relay-v1-vectors.json"
swiftc -swift-version 5 -parse-as-library -o "$OUT/lifecycle" "$OUT/Models.swift" "$OUT/Profile.swift" \
  "$OUT/Lifecycle.swift" "$ROOT/AirSIM/RelayPathState.swift" "$ROOT/scripts/RelayPathChecks.swift" \
  "$ROOT/AirSIM/PrivateRelayClient.swift" "$ROOT/scripts/PrivateRelayLifecycleChecks.swift"
"$OUT/lifecycle"
if [ "$#" -gt 0 ]; then
  [ "$1" = "--docker" ] && [ "$#" = 2 ] || { echo "Usage: $0 [--docker TEST_LOOPBACK_PORT]"; exit 2; }
  case "$AIRSIM_PRIVATE_PROJECT" in airsim-tether-check-*) ;; *) exit 2;; esac
  APP="$ROOT/../android/phone-control-app"
  ANDROID_TESTS="$APP/build/pure-local-tests"
  test -f "$ANDROID_TESTS/com/airsim/phonecontrol/PrivateRelayDockerPeer.class" ||
    { echo "Run ./android-standalone/test.sh first"; exit 2; }
  JAVA_BIN="$(dirname "$(command -v java)")/java"
  JDK=${JAVA_HOME:-/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home}
  if [ -x "$JDK/bin/java" ]; then JAVA_BIN="$JDK/bin/java"; fi
  export JAVA_BIN
  export CLASSPATH="$ANDROID_TESTS:$APP/build/dependencies/json-20240303.jar:$APP/build/jvm-test:$ROOT/../android-standalone/build/android/classes"
  cp "$ROOT/scripts/PrivateRelayQRCheck.swift" "$OUT/main.swift"
  swiftc -swift-version 5 -suppress-warnings -o "$OUT/docker" "$OUT/main.swift" "$OUT/Models.swift" "$OUT/Command.swift" \
    "$ROOT/AirSIM/E2ESMS.swift" "$ROOT/AirSIM/E2ESMSPush.swift" "$ROOT/AirSIM/E2EKeyStore.swift" "$ROOT/AirSIM/RelayEgressGate.swift" \
    "$ROOT/AirSIM/PrivateRelay.swift" "$ROOT/AirSIM/PrivateRelayClient.swift"
  "$ROOT/../push-relay-worker/self-hosted/start.sh" pair | "$OUT/docker" https://relay.example:8443 "$2"
fi
