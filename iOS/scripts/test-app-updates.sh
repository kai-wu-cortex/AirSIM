#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=$(mktemp -d "${TMPDIR:-/tmp}/airsim-ios-update-tests.XXXXXX")
trap 'rm -rf "$OUT"' EXIT
python3 - "$ROOT" "$OUT" <<'PY'
from pathlib import Path
import sys
root, out = map(Path, sys.argv[1:])
source = (root/'AirSIM/AppUpdateView.swift').read_text()
channel = source[source.index('enum AppUpdateChannel {'):source.index('struct AppUpdateSheet:')]
(out/'AppUpdateChannel.swift').write_text('import Foundation\n' + channel)
PY
xcrun swiftc "$ROOT/AirSIM/AppReleasePolicy.swift" "$OUT/AppUpdateChannel.swift" "$ROOT/AirSIM/AppUpdateController.swift" "$ROOT/UpdatePolicySmoke/main.swift" -o "$OUT/tests"
"$OUT/tests"
xcrun swiftc "$ROOT/AirSIM/Sponsorship.swift" "$ROOT/UpdatePolicySmoke/SponsorshipChecks.swift" -o "$OUT/sponsor"
"$OUT/sponsor" "$ROOT/AirSIM/SponsorWeChat.jpg" "$@"
