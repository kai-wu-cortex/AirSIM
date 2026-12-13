#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=$(mktemp -d "${TMPDIR:-/tmp}/airsim-notification.XXXXXX")
trap 'rm -rf "$OUT"' EXIT
python3 - "$ROOT" "$OUT" <<'PY'
from pathlib import Path
import sys
root, out = map(Path, sys.argv[1:])
s = (root/'AirSIM/BackgroundStandbyController.swift').read_text()
production = s[s.index('@MainActor\nfinal class SMSNotificationCoordinator'):]
fixture = (root/'NotificationOwnershipSmoke/main.swift').read_text()
identity = (root/'AirSIM/E2ESMSPush.swift').read_text().split('enum SMSNotificationIdentity {', 1)[1]
extension = (root/'AirSIMNotificationService/NotificationService.swift').read_text().replace('import UserNotifications', '')
(out/'main.swift').write_text(fixture.replace('// PRODUCTION_IDENTITY', 'enum SMSNotificationIdentity {' + identity)
    .replace('// PRODUCTION_EXTENSION', extension).replace('// PRODUCTION_NOTIFIERS', production))
PY
xcrun swiftc -parse-as-library "$OUT/main.swift" -o "$OUT/checks"
"$OUT/checks"
