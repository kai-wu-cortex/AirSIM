#!/bin/bash
# Desktop-only command path, using the framework ABI from SDK 35 and a fake modem.
set -eu
cd "$(dirname "$0")/../.."
export JAVA_HOME=${JAVA_HOME:-$(/usr/libexec/java_home -v 17)}
export PATH="$JAVA_HOME/bin:$PATH"
export ANDROID_SDK_ROOT=${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
export AIRSIM_SMS_TEST="$out"
app=android/phone-control-app
jar="$app/build/dependencies/json-20240303.jar"
bc=$(sh "$app/crypto-dependency.sh")
if [ ! -f "$jar" ]; then sh "$app/test-e2e-sms.sh"; fi
test "$(shasum -a 256 "$jar" | awk '{print $1}')" = 3cf6cd6892e32e2b4c1c39e0f52f5248a2f5b37646fdfbb79a66b46b618414ed
sdk="$ANDROID_SDK_ROOT/platforms/android-35/android.jar"
src=com/airsim/phonecontrol
javac --release 17 -cp "$sdk:$bc:$jar:$app/build/dependencies/*" -d "$out/host" \
  -sourcepath "$app/src:android/phone-audio-bridge/src" \
  "$app/src/$src/StandaloneAgentGateway.java" "$app/src/$src/SMSCommandExecutor.java"
javac --release 17 -d "$out/fakes" -cp "$out/host:$jar:$bc:$sdk" tests/sms-out/java/*.java \
  "$app/test/cloud-call/$src/BridgeLog.java" "$app/test/cloud-call/android/os/SystemClock.java"
export AIRSIM_SMS_CP="$out/fakes:$out/host:$jar:$bc:$sdk"
swiftc iOS/AirSIM/SealedSMS.swift tests/sms-out/main.swift -o "$out/client"
node tests/sms-out/check.mjs "${1:-}"
if [ "${1:-}" = simulator ]; then
  xcodebuild -project iOS/AirSIM.xcodeproj -scheme AirSIM -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$out/DerivedData" CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES ARCHS=arm64 build-for-testing
  (
    cd "$out"
    openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=Test-CA \
      -addext basicConstraints=critical,CA:TRUE -keyout ca.key -out ca.crt
    openssl req -new -newkey rsa:2048 -nodes -subj /CN=localhost -keyout leaf.key -out leaf.csr
    printf '%s\n' 'subjectAltName=IP:127.0.0.1' 'extendedKeyUsage=serverAuth' 'basicConstraints=CA:FALSE' >leaf.ext
    openssl x509 -req -in leaf.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 1 -extfile leaf.ext -out leaf.crt
  )
fi
if [ "${1:-}" = relay ] || [ "${1:-}" = simulator ]; then node tests/sms-out/relay.mjs "$1"; fi
