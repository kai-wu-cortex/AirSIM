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
PY
swift test --package-path "$OUT"
