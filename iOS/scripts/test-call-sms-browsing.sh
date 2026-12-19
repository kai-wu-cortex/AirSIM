#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=$(mktemp -d "${TMPDIR:-/tmp}/airsim-call-sms.XXXXXX")
trap 'rm -rf "$OUT"' EXIT
python3 - "$ROOT" "$OUT" <<'PY'
from pathlib import Path
import sys
root, out = map(Path, sys.argv[1:])
source = (root / 'AirSIM/RootView.swift').read_text()
state = source[source.index('struct CallBrowsingState:'):source.index('private struct InAppCallOverlayVisibleKey:')]
lifecycle = (root / 'AirSIM/CallLifecycleStore.swift').read_text()
lifecycle = lifecycle[:lifecycle.index('/// 单通话状态的唯一归并器')]
tests = (root / 'AirSIMTests/AirSIMTests.swift').read_text()
start = tests.index('final class CallBrowsingStateTests:')
# End at this class's closing brace, before any attributes of the next test.
end = tests.index('\n}', start) + 2
tests = tests[start:end]
(out / 'Sources/CallBrowsing').mkdir(parents=True)
(out / 'Tests/CallBrowsingTests').mkdir(parents=True)
(out / 'Sources/CallBrowsing/State.swift').write_text(lifecycle + '\n' + state)
(out / 'Tests/CallBrowsingTests/Checks.swift').write_text('import Foundation\nimport XCTest\n@testable import CallBrowsing\n' + tests)
(out / 'Package.swift').write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "CallBrowsing", platforms: [.macOS(.v13)],
    targets: [.target(name: "CallBrowsing"), .testTarget(name: "CallBrowsingTests", dependencies: ["CallBrowsing"])])
''')
PY
# The production presentation state and the same XCTest cases used on iOS.
# Does not replace the simulator UI journeys or real-device audio validation.
swift test --package-path "$OUT" --jobs 2
