#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
# Run the production state machines, packet queue, and binding tests without a simulator.
python3 - "$ROOT" <<'PY'
from pathlib import Path
import subprocess, sys, tempfile

root = Path(sys.argv[1])
def section(text, start, end):
    a = text.index(start)
    return text[a:text.index(end, a)]

with tempfile.TemporaryDirectory(prefix="airsim-cloud-uplink-") as tmp:
    out = Path(tmp)
    src = out/'Sources/CloudUplink'
    tests = out/'Tests/CloudUplinkTests'
    src.mkdir(parents=True)
    tests.mkdir(parents=True)
    (out/'Package.swift').write_text('''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "CloudUplink", platforms: [.macOS(.v13)],
    targets: [.target(name: "CloudUplink"), .testTarget(name: "CloudUplinkTests", dependencies: ["CloudUplink"])],
    swiftLanguageModes: [.v5])
''')
    session = (root/'AirSIM/IPhoneCloudCallSession.swift').read_text()
    lifecycle = (root/'AirSIM/CallLifecycleStore.swift').read_text()
    (src/'Models.swift').write_text('import Foundation\nimport AVFoundation\n'
        + section(lifecycle, 'enum CallLifecycleState:', 'enum CallLifecycleSource:')
        + section(session, 'enum CloudCallAudioState:', 'enum CloudMediaTransport:')
        + section(session, 'struct CloudPCMPlaybackWindow', 'enum CloudCallRetryPolicy')
        + section(session, 'enum CloudCallAnswerPolicy', 'struct CloudCallControlCredentials:')
        + section(session, 'struct CloudUplinkWindow', 'private final class IPhoneCloudCallMediaBridge')
        + section(session, 'struct CloudPCMResampler', 'private final class IPhoneCloudVoicePCMEncoder'))
    (src/'CallRecording.swift').write_text((root/'AirSIM/CallRecording.swift').read_text())
    cases = (root/'AirSIMTests/AirSIMTests.swift').read_text()
    # Exercise the same pacing, expiry and playout assertions as the app target.
    # Pull only those methods from the larger application-dependent test suite.
    queue_cases = ''.join(
        section(cases, '    func ' + name + '()', '\n    }\n') + '\n    }\n'
        for name in (
            'testCloudUplinkDoesNotReplayHalfSecondOldSpeech',
            'testCloudUplinkNeverBurstsAfterBlockedSend',
            'testCloudUplinkDropsStaleBacklog',
            'testCloudBufferConcealsOnlyShortGapWithoutReprimingImmediately',
            'testCloudBufferBoundsBurstToLessThan300Milliseconds',
            'testCloudDownlinkPrimesAndReordersBurst',
            'testCloudDownlinkLimitsLateBurstLatency',
            'testCloudPlaybackReserveRefillsOnRenderedFrames',
        )
    )
    (tests/'Tests.swift').write_text('import XCTest\nimport AVFoundation\n@testable import CloudUplink\n'
        + 'final class CloudQueueRegressionTests: XCTestCase {\n' + queue_cases + '}\n'
        + section(cases, 'final class CloudAudioBufferPreferenceTests:', '\n}\n') + '\n}\n'
        + section(cases, 'final class CloudMediaBindingTests:', '@MainActor\nfinal class IncomingAnswerRouteResolverTests:'))
    subprocess.run(['swift', 'test', '--package-path', tmp, '-j', '2'], check=True)
PY
