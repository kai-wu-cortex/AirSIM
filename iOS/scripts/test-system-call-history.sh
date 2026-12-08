#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=$(mktemp -d "${TMPDIR:-/tmp}/airsim-system-history.XXXXXX")
trap 'rm -rf "$OUT"' EXIT
python3 - "$ROOT" "$OUT" <<'PY'
from pathlib import Path
import sys
root, out = map(Path, sys.argv[1:])
source = (root/'AirSIM/CallKitController.swift').read_text()
models = (root/'AirSIM/APIModels.swift').read_text()
session = source[source.index('private struct SystemCallHistorySession'):source.index('/// 把系统 CallKit 操作')].replace('private struct', 'struct', 1)
wrapper = source[source.index('    func bindOutgoingHistory('):source.index('    /// A cloud call UUID')]
controller = 'final class Controller { var currentUUID: UUID?; var historySession: SystemCallHistorySession?\n'+wrapper+'\n}'
fixture = (root/'SystemCallHistorySmoke/main.swift').read_text()
fixture = fixture.replace('// PRODUCTION_MODELS', models[models.index('struct CallRecord:'):models.index('struct CallStatus:')])
fixture = fixture.replace('// PRODUCTION_SESSION', session).replace('// PRODUCTION_CONTROLLER', controller)
(out/'main.swift').write_text(fixture)
PY
xcrun swiftc "$ROOT/Shared/CallerNumber.swift" "$OUT/main.swift" -o "$OUT/checks"
"$OUT/checks"
