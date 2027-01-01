#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=$(mktemp -d "${TMPDIR:-/tmp}/airsim-recent-sim.XXXXXX")
trap 'rm -rf "$OUT"' EXIT
python3 - "$ROOT" "$OUT" <<'PY'
from pathlib import Path
import sys
root, out = map(Path, sys.argv[1:])
src = out/'Sources/RecentSIM'
tests = out/'Tests/RecentSIMTests'
src.mkdir(parents=True); tests.mkdir(parents=True)
(out/'Package.swift').write_text('''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "RecentSIM", platforms: [.macOS(.v13)],
    targets: [.target(name: "RecentSIM"), .testTarget(name: "RecentSIMTests", dependencies: ["RecentSIM"])],
    swiftLanguageModes: [.v5])
''')
s = (root/'AirSIM/APIModels.swift').read_text()
models = s[s.index('struct CallRecord:'):s.index('struct CallStatus:')]
models += s[s.index('struct AndroidSIMSlot:'):s.index('struct AndroidAgentMetadata:')]
models += s[s.index('struct RecentCallSIMPresentation:'):s.index('struct RecentCallGroup:')]
registry = (root/'AirSIM/DeviceCallRegistry.swift').read_text()
models += registry[registry.index('struct DeviceCallKey:'):registry.index('enum DeviceCallEffect:')]
lifecycle = (root/'AirSIM/CallLifecycleStore.swift').read_text()
models += lifecycle[lifecycle.index('enum CallLifecycleState:'):lifecycle.index('struct CallLifecycleStore:')]
router = (root/'AirSIM/DeviceCallActionRouter.swift').read_text()
models += router[router.index('struct LockedDeviceCallRoute:'):router.index('@MainActor')]
push = (root/'AirSIM/VoIPPushController.swift').read_text()
models += push[push.index('enum CallTransport:'):push.index('enum CallTransportPathLossAction:')]
(src/'Models.swift').write_text('import Foundation\n'+models)
snapshot = (root/'Shared/AirSIMWidgetSnapshot.swift').read_text()
(src/'Signals.swift').write_text('import Foundation\n'+snapshot[snapshot.index('struct AndroidSIMSignal:'):snapshot.index('struct AirSIMWidgetSnapshot:')])
for name in ('E2ESMS.swift', 'E2ESMSPush.swift', 'E2EKeyStore.swift'):
    (src/name).write_text((root/'AirSIM'/name).read_text())
(src/'CallerNumber.swift').write_text((root/'Shared/CallerNumber.swift').read_text())
view = (root/'AirSIM/RootView.swift').read_text()
(src/'Choice.swift').write_text('import Foundation\n'+view[view.index('struct CallbackSIMDialRequest:'):view.index('private struct CallbackSIMDialChoice:')])
diag = (root/'AirSIM/VoIPPushController.swift').read_text()
(src/'Diagnostics.swift').write_text('import Foundation\n'+diag[diag.index('enum CloudSelfTestStepID:'):diag.index('struct CloudModeCapabilities:')])
s = (root/'AirSIMTests/MinimalSMSAndHangupTests.swift').read_text()
selected = s[s.index('final class SIMAccountSelectionConsistencyTests:'):s.index('final class SMSCodeHighlightTests:')]
dial = s[s.index('final class RecentCallDialTargetTests:'):s.index('    func testCallbackDispatchIgnoresDialpadDevice')]
(tests/'Tests.swift').write_text('import XCTest\n@testable import RecentSIM\n'+selected+dial+'\n}\n')
PY
swift test --package-path "$OUT"
