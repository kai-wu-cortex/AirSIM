#!/bin/sh
# Run the production reconciler and its XCTest suite with a fake ActivityKit store.
# No simulator, device, network, clock changes or actual Live Activities required.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=$(mktemp -d "${TMPDIR:-/tmp}/airsim-island-tests.XXXXXX")
trap 'rm -rf "$OUT"' EXIT
python3 - "$ROOT" "$OUT" <<'PY'
from pathlib import Path
import sys
root, out = map(Path, sys.argv[1:])
tests = out/'Tests/IslandTests'
tests.mkdir(parents=True)
(out/'Package.swift').write_text('''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "Island", platforms: [.macOS(.v13)],
    targets: [.testTarget(name: "IslandTests")], swiftLanguageModes: [.v5])
''')

def section(s, start, end):
    i = s.index(start)
    return s[i:s.index(end, i)]

w = (root/'Shared/AirSIMWidgetSnapshot.swift').read_text()
s = (root/'Shared/AirSIMLiveActivityShared.swift').read_text()
a = (root/'AirSIM/APIModels.swift').read_text()
p = (root/'AirSIM/ConnectionModePreference.swift').read_text()
c = (root/'AirSIM/LiveActivityController.swift').read_text()
t = (root/'AirSIMTests/AirSIMTests.swift').read_text()
models = w[:w.index('struct AirSIMWidgetStore')]
models += section(s, 'struct AirSIMCallActivityAttributes:', 'enum LiveActivityVisualPolicy').replace(': ActivityAttributes {', '{', 1)
models += section(s, 'enum LiveActivitySIMNumberPreference {', 'enum IslandActionLayout {')
models += section(a, 'struct CallRecord:', 'struct CallStatus:')
models += section(a, 'struct ModemStatus:', 'struct NetworkTrafficSnapshot:')
models += section(a, 'struct AndroidAgentPresentation:', 'enum ModuleConnectionSummary:')
models += section(p, 'struct PairedAndroidDeviceRecord:', 'enum PairedAndroidDeviceStore')
models += section(c, 'struct LiveActivityAgentSnapshot:', '@MainActor\nfinal class SystemLiveActivityStore')
models += c[c.index('@MainActor\nfinal class LiveActivityController'):]
(tests/'Models.swift').write_text(models)
(tests/'CallerNumber.swift').write_text((root/'Shared/CallerNumber.swift').read_text())

selected = section(t, '@MainActor\nfinal class LiveActivityReconciliationTests:', '    func testShortcutVisibility')
selected += section(t, '    private func state(_ online: Bool)', '    func testRegistrationDeclaresStatusSurface') + '}\n'
selected += section(t, '@MainActor\nfinal class IslandShortcutRenewalTests:', 'final class CallKitNumberPresentationTests:')
(tests/'IslandTests.swift').write_text('import XCTest\n' + selected + '''
typealias SystemLiveActivityStore = MemoryActivityStore
extension MemoryActivityStore { convenience init() { self.init([]) } }
''')
PY
swift test --package-path "$OUT" --jobs 2
