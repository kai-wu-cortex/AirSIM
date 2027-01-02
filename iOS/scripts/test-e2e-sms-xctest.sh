#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=$(mktemp -d "${TMPDIR:-/tmp}/airsim-e2e-sms-xctest.XXXXXX")
trap 'rm -rf "$OUT"' EXIT
python3 - "$ROOT" "$OUT" <<'PY'
from pathlib import Path
import sys
root,out=map(Path,sys.argv[1:])
source=out/'Sources/SMSCore';tests=out/'Tests/SMSCoreTests'
source.mkdir(parents=True);tests.mkdir(parents=True)
(out/'Package.swift').write_text('''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "SMSCore", platforms: [.macOS(.v13)],
    targets: [.target(name: "SMSCore"), .testTarget(name: "SMSCoreTests", dependencies: ["SMSCore"])], swiftLanguageModes: [.v5])
''')
for name in ('E2ESMS.swift','E2ESMSPush.swift','E2EKeyStore.swift','E2EPairing.swift'):
    (source/name).write_text((root/'AirSIM'/name).read_text())
for name in ('E2ESMSTests.swift','E2ESMSKeyContinuityTests.swift'):
    (tests/name).write_text((root/'AirSIMTests'/name).read_text().replace('@testable import AirSIM','@testable import SMSCore'))
# Exercise the app's actual SMS transport decoders without loading CallKit or CoreBluetooth.
models=(root/'AirSIM/APIModels.swift').read_text()
push=(root/'AirSIM/VoIPPushController.swift').read_text()
ble=(root/'AirSIM/VoBLECentralController.swift').read_text()
standby=(root/'AirSIM/BackgroundStandbyController.swift').read_text()
(source/'Transports.swift').write_text('import Foundation\n'+
    models[models.index('enum SMSDirection:'):models.index('struct SMSStatus:')]+
    push[push.index('struct PushRegistrationLedger<'):push.index('enum PushDiagnostics {')]+
    push[push.index('enum RemoteSMSPushError:'):push.index('@MainActor\nfinal class VoIPPushController')]+
    ble[ble.index('struct VoBLEAndroidSMS:'):ble.index('enum VoBLECentralError:')]+
    '\nstruct IncomingSMSNotificationTarget {\n'+
    standby[standby.index('    static func missingEncryptedMessages('):standby.index('    static func resolve(userInfo:')]+
    '}\n')
app=(root/'AirSIMTests/E2ESMSAppTests.swift').read_text()
(tests/'TransportTests.swift').write_text('import XCTest\n@testable import SMSCore\nfinal class TransportTests: XCTestCase {\n'+
    app[app.index('    func testOfflineRecoveryAfterUnlock'):app.index('    func testUntrustedCloudPush')]+
    app[app.index('    func testSameAddressAfterNetworkChange'):app.index('    private var registration: AgentPushRegistration')]+
    app[app.index('    func testPushDecryptsVector()'):app.index('    func testRegistrationNeverEncodesE2EKey()')]+'}\n')
PY
swift test --package-path "$OUT"
