#!/bin/bash
set -eu
dir="${AIRSIM_SMS_TEST:?}"
products="$dir/DerivedData/Build/Products"
sim=$(xcrun simctl create "AirSIM-SMS-$(uuidgen)" com.apple.CoreSimulator.SimDeviceType.iPhone-16 \
  "${AIRSIM_TEST_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-18-5}")
trap 'xcrun simctl shutdown "$sim" || true; xcrun simctl delete "$sim"' EXIT
xcrun simctl boot "$sim"
xcrun simctl bootstatus "$sim" -b
xcrun simctl keychain "$sim" add-root-cert "$dir/ca.crt"
python3 - "$products" <<'PY'
from pathlib import Path
import os, plistlib, sys
products = Path(sys.argv[1])
run = plistlib.loads(next(products.glob("AirSIM_*.xctestrun")).read_bytes())
unit = run["AirSIMTests"]
unit["EnvironmentVariables"].update(AIRSIM_UI_FIXTURE="sms-navigation",
    AIRSIM_SMS_PAIR=os.environ["AIRSIM_SMS_PAIR"], AIRSIM_SMS_PORT=os.environ["AIRSIM_SMS_PORT"])
unit["CommandLineArguments"] = ["-airsim.connection-mode", "vowlan"]
(products / "sms.xctestrun").write_bytes(plistlib.dumps(run))
PY
xcodebuild test-without-building -xctestrun "$products/sms.xctestrun" \
  -destination "platform=iOS Simulator,id=$sim" -parallel-testing-enabled NO \
  -resultBundlePath "$dir/SMS.xcresult" \
  -only-testing:AirSIMTests/RemoteDirectTests/testPublicPairingCommitsTheNegotiatedSMSKey \
  -only-testing:AirSIMTests/OutgoingSMSTests \
  -only-testing:AirSIMTests/E2ESMSTests \
  -only-testing:AirSIMTests/E2ESMSAppTests \
  -only-testing:AirSIMTests/E2ESMSKeyContinuityTests \
  -only-testing:AirSIMTests/SMSNotificationReadTests \
  -only-testing:AirSIMTests/LocalDeviceDirectoryTests/testProductionTwoDeviceChainUsesAuthenticatedAPIsAndNeverRetargetsA
