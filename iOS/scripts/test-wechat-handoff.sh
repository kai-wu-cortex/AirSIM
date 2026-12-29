#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
OUT=$(mktemp -d)
umask 077
PEER=''
REMOTE=''
cleanup() {
    if [ -n "$PEER" ]; then kill "$PEER" 2>/dev/null || true; fi
    if [ -n "$REMOTE" ]; then
        adb shell "rm -f '$REMOTE/classes.dex'; rmdir '$REMOTE'" || true
    fi
    rm -rf "$OUT"
}
trap cleanup EXIT
# Compile the production signer and encoding, without the app's Keychain and UIKit targets.
sed -n -e '1,/^enum VoWLANCredentialStore/{ /^enum VoWLANCredentialStore/!p; }' \
    -e '/^private extension Data/,$p' iOS/AirSIM/VoWLANAuth.swift > "$OUT/Signer.swift"
{
    echo 'import AVFoundation'
    sed -n '/^final class VoicePCMEncoder:/,/^enum VoiceAudioError:/ { /^enum VoiceAudioError:/!p; }' \
        iOS/AirSIM/AudioSessionController.swift
} > "$OUT/Encoder.swift"
# Exercise the real endpoint and route validation as well as the actual transport.
{
    echo 'import Foundation'
    echo 'import Darwin'
    sed -n -e '/^struct VoWLANEndpoint:/,/^}/p' \
        -e '/^enum VoWLANControllerError:/,/^}/p' iOS/AirSIM/VoWLANController.swift
    sed -n '/^enum RemoteDirectHost {/,/^}/p' iOS/Shared/WatchCallPayload.swift
    sed -n -e '/^enum LocalWiFiSubnet {/,/^}/p' \
        -e '/^enum VoWLANNetworkRoutePolicy {/,/^}/p' iOS/AirSIM/WiredHTTPTransport.swift
} > "$OUT/Endpoint.swift"
if [ "${1:-}" = "--unit" ]; then
    mkdir -p "$OUT/Sources/LAN" "$OUT/Tests/LANTests"
    cp "$OUT"/*.swift iOS/AirSIM/NetworkRoutePreferences.swift iOS/AirSIM/WeChatWire.swift \
        iOS/AirSIM/WeChatTransport.swift "$OUT/Sources/LAN/"
    cat > "$OUT/Package.swift" <<'SWIFT'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "LAN", platforms: [.macOS(.v13)],
    targets: [.target(name: "LAN"), .testTarget(name: "LANTests", dependencies: ["LAN"])])
SWIFT
    # The lifecycle and UI cases require iOS. Run the three portable XCTest cases unchanged.
    python3 - "$OUT/Tests/LANTests/WeChatTests.swift" <<'PY'
from pathlib import Path
import sys
suite=Path('iOS/AirSIMTests/AirSIMTests.swift').read_text().split('final class WeChatHandoffTests: XCTestCase {',1)[1]
methods = []
for fn in ('testOnlyCurrentVerifiedLocalDeviceCanStart', 'testInvalidCodeChallengeAndPacketAreRejected',
           'testSyntheticMicrophoneDownsampleAndMute'):
    start=suite.index('    func '+fn+'(')
    end=suite.index('\n    }',start)+6
    methods.append(suite[start:end])
Path(sys.argv[1]).write_text('import AVFoundation\nimport XCTest\n@testable import LAN\n'
    'final class WeChatHandoffTests: XCTestCase {\n'+'\n'.join(methods)+'\n}\n')
PY
    swift test --package-path "$OUT" --jobs 2
    exit
fi
xcrun swiftc -parse-as-library "$OUT/Signer.swift" "$OUT/Encoder.swift" "$OUT/Endpoint.swift" \
    iOS/AirSIM/NetworkRoutePreferences.swift iOS/AirSIM/WeChatWire.swift iOS/AirSIM/WeChatTransport.swift \
    iOS/WeChatHandoffSmoke/Smoke.swift -o "$OUT/test"
export JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home}
APP=android/phone-control-app
"$JAVA_HOME/bin/javac" --release 17 -d "$OUT" -sourcepath "$APP/src:$APP/test" \
    "$APP/test/com/airsim/phonecontrol/WeChatLoopbackPeer.java"
case "${1:-}" in
    --android-wifi)
        test -n "${ANDROID_SERIAL:-}" || { echo "Set ANDROID_SERIAL for the test phone"; exit 1; }
        SDK_ROOT=${ANDROID_SDK_ROOT:-/opt/homebrew/share/android-commandlinetools}
        "$SDK_ROOT/build-tools/35.0.0/d8" --lib "$SDK_ROOT/platforms/android-35/android.jar" --min-api 33 \
            --output "$OUT" "$OUT"/com/airsim/phonecontrol/*.class
        REMOTE=$(adb shell mktemp -d /data/local/tmp/airsim-wx.XXXXXXXX | tr -d '\r')
        case "$REMOTE" in /data/local/tmp/airsim-wx.????????) ;; *) REMOTE=''; exit 1;; esac
        adb push "$OUT/classes.dex" "$REMOTE/classes.dex" >/dev/null
        adb shell chmod 400 "$REMOTE/classes.dex"
        adb shell -T "CLASSPATH='$REMOTE/classes.dex' app_process /system/bin com.airsim.phonecontrol.WeChatLoopbackPeer wlan" > "$OUT/peer" &
        ;;
    "")
        "$JAVA_HOME/bin/java" -cp "$OUT" com.airsim.phonecontrol.WeChatLoopbackPeer > "$OUT/peer" &
        ;;
    *) echo "Usage: $0 [--unit|--android-wifi]"; exit 2 ;;
esac
PEER=$!
for trial in $(seq 1 100); do
    [ -s "$OUT/peer" ] && break
    kill -0 "$PEER" 2>/dev/null || { wait "$PEER"; exit 1; }
    sleep 0.1
done
"$OUT/test" < "$OUT/peer"
wait "$PEER"
PEER=''
