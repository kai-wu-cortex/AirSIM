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
sms = (root/'AirSIMTests/E2ESMSTests.swift').read_text()
fixture += '\n' + sms[sms.index('enum E2ESMSFixture {'):]
extension = (root/'AirSIMNotificationService/NotificationService.swift').read_text().replace('import UserNotifications', '')
(out/'main.swift').write_text(fixture
    .replace('// PRODUCTION_EXTENSION', extension).replace('// PRODUCTION_NOTIFIERS', production))
PY
xcrun swiftc -parse-as-library "$OUT/main.swift" "$ROOT/AirSIM/E2ESMS.swift" \
  "$ROOT/AirSIM/E2EKeyStore.swift" "$ROOT/AirSIM/E2ESMSPush.swift" "$ROOT/AirSIM/PrivateRelay.swift" -o "$OUT/checks"
"$OUT/checks"
