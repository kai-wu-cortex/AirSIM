#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=$(mktemp -d "${TMPDIR:-/tmp}/airsim-callkit-filter.XXXXXX")
trap 'rm -rf "$OUT"' EXIT
# Run the production classifier, incoming-report callback and tone suppression
# getter on macOS. Replace only the platform/provider and owning-app boundaries.
python3 - "$ROOT" "$OUT" <<'PY'
from pathlib import Path
import sys
root, out = map(Path, sys.argv[1:])
source = (root / 'AirSIM/CallKitController.swift').read_text()
policy = source[source.index('enum CallKitIncomingReportPolicy {'):source.index('/// History facts survive')]
callback = source[source.index('    private func reportIncomingIfNeeded('):source.index('    private func finishCurrentCall(')]
suppression = source[source.index('    var suppressesInAppIncomingRingtone:'):source.index('    func watchCallUUID(')]
fixture = (root / 'CallKitIncomingFilterSmoke/main.swift').read_text()
(out / 'main.swift').write_text(fixture.replace('// PRODUCTION_POLICY', policy).replace('// PRODUCTION_REPORT', callback + suppression))
PY
xcrun swiftc -parse-as-library -module-cache-path "$OUT/cache" "$OUT/main.swift" -o "$OUT/checks"
"$OUT/checks"
