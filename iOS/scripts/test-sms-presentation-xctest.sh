#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=$(mktemp -d "${TMPDIR:-/tmp}/airsim-presentation-xctest.XXXXXX")
trap 'rm -rf "$OUT"' EXIT
python3 - "$ROOT" "$OUT" <<'PY'
from pathlib import Path
import sys
root, out = map(Path, sys.argv[1:])
source = out/'Sources/PresentationCore'
tests = out/'Tests/PresentationCoreTests'
source.mkdir(parents=True)
tests.mkdir(parents=True)
(out/'Package.swift').write_text('''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "PresentationCore", platforms: [.macOS(.v13)],
    targets: [.target(name: "PresentationCore"),
              .testTarget(name: "PresentationCoreTests", dependencies: ["PresentationCore"])],
    swiftLanguageModes: [.v5])
''')
for name in ('SMSConversationPresentation.swift', 'E2ESMS.swift', 'E2ESMSPush.swift', 'E2EKeyStore.swift'):
    (source/name).write_text((root/'AirSIM'/name).read_text())
models = (root/'AirSIM/APIModels.swift').read_text()
(source/'Models.swift').write_text('import Foundation\n' +
    models[models.index('enum SMSDirection:'):models.index('struct SMSStatus:')])
cases = (root/'AirSIMTests/SMSConversationPresentationTests.swift').read_text()
(tests/'PresentationTests.swift').write_text(cases.replace('@testable import AirSIM',
                                                         '@testable import PresentationCore'))
PY
swift test --package-path "$OUT"
