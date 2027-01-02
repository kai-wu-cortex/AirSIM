#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=$(mktemp -d "${TMPDIR:-/tmp}/airsim-private.XXXXXXXX")
trap 'rm -rf "$OUT"' EXIT
# Test the production payload encoders on macOS without linking CallKit or opening a socket.
python3 - "$ROOT" "$OUT" <<'PY'
from pathlib import Path
import sys
root, out = map(Path, sys.argv[1:])
import plistlib, subprocess
project = plistlib.loads(subprocess.check_output([
    'plutil', '-convert', 'xml1', '-o', '-', str(root/'AirSIM.xcodeproj/project.pbxproj')
]))['objects']
target = next(v for v in project.values() if v.get('isa') == 'PBXNativeTarget' and v.get('name') == 'AirSIM')
configs = {project[k]['name']: project[k]['buildSettings']
           for k in project[target['buildConfigurationList']]['buildConfigurations']}
for name, aps, environment in [('Debug','development','sandbox'),('Release','production','production')]:
    settings = configs[name]
    assert (settings['APS_ENVIRONMENT'], settings['AIRSIM_APNS_ENVIRONMENT']) == (aps, environment)
assert configs['Debug']['AIRSIM_WAKE_GATEWAY_URL'] == 'https://118.178.109.247:18444'
release = configs['Release']
assert release['AIRSIM_OFFICIAL_ORIGIN'] == 'https://airsim-push.remotepilot.site'
assert release['AIRSIM_PUSH_RELAY_URL'] == release['AIRSIM_WAKE_GATEWAY_URL'] == '$(AIRSIM_OFFICIAL_ORIGIN)'
print('Official Relay and wake share the production origin, APNs sandbox remains separate')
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
(out/'Lifecycle.swift').write_text(controller.replace('import UIKit','import Combine').replace('import DeviceCheck','') +
    '\nextension PrivateRelayController { static func relaunchedForTest() -> PrivateRelayController { .init() } }\n')
keys=(root/'AirSIM/E2EKeyStore.swift').read_text()
profile=(root/'AirSIM/PrivateRelay.swift').read_text()
(out/'Profile.swift').write_text(keys[:keys.index('enum E2EKeyStoreError:')]+profile[:profile.index('enum PrivateRelayVault {')])
PY
swiftc -swift-version 5 -suppress-warnings -parse-as-library -o "$OUT/tests" "$OUT/Models.swift" \
  "$ROOT/AirSIM/E2EKeyStore.swift" "$ROOT/AirSIM/RelayEgressGate.swift" \
  "$ROOT/AirSIM/PrivateRelay.swift" "$ROOT/AirSIM/PrivateRelayClient.swift" \
  "$ROOT/AirSIM/PrivateRelayDeploymentPrompt.swift" "$ROOT/scripts/PrivateRelayChecks.swift"
"$OUT/tests" "$ROOT/../docs/protocols/private-relay-v1-vectors.json" "$OUT/prompts.json"
# The public copy-and-paste version must match the default, signed App configuration.
cmp "$OUT/DEPLOY-PROMPT.txt" "$ROOT/../push-relay-worker/self-hosted/DEPLOY-PROMPT.txt"
# Exercise the literal deployment lines against start.sh in a disposable directory.
# Stub only Docker, with no inherited environment, daemon access, real credentials or QR.
python3 - "$ROOT" "$OUT" <<'PY'
import json, pathlib, shutil, subprocess, sys
root, out = map(pathlib.Path, sys.argv[1:])
docker = out / "docker"
docker.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> calls\n')
docker.chmod(0o700)
cases = [('192.0.2.5','auto',''), ('relay.example','auto',''),
         ('relay.example:8443','external','https://wake.example'),
         ('relay.example','auto','https://custom.example:9443')]
prompts = json.loads((out/'prompts.json').read_text())
assert len(prompts) == len(cases)
for i, (prompt, (host, mode, wake)) in enumerate(zip(prompts, cases)):
    work = out / str(i)
    work.mkdir()
    shutil.copy2(root.parent / 'push-relay-worker/self-hosted/start.sh', work / 'start.sh')
    cmd, = [line for line in prompt.splitlines() if line.startswith('ALLOWED_BUNDLE_ID=')]
    env = dict(PATH=str(out)+':/usr/bin:/bin', HOST=host, AIRSIM_PRIVATE_PROJECT='airsim-prompt-test')
    subprocess.run(['/bin/sh', '-eu', '-c', cmd], cwd=work, env=env, check=True)
    settings = dict(line.split('=',1) for line in (work/'.private-relay.env').read_text().splitlines())
    assert settings == dict(PRIVATE_ORIGIN='https://'+host, RELAY_TLS_MODE=mode, RELAY_LOOPBACK_PORT='8787',
                            ALLOWED_BUNDLE_ID='org.example.airsim', WAKE_GATEWAY_URL=wake)
    calls = (work/'calls').read_text()
    assert 'compose --project-name airsim-prompt-test' in calls and ' up --no-build --wait' in calls
    assert ' pair' not in calls and ' down' not in calls
print("Private Relay prompt and start.sh agree: public IP, domain and external HTTPS, no invitations")
PY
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
