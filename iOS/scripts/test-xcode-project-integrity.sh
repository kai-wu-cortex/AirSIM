#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
python3 - "${1:-$ROOT/AirSIM.xcodeproj/project.pbxproj}" <<'PY'
from collections import Counter
from pathlib import Path
import re,sys
text=Path(sys.argv[1]).read_text()
ids=re.findall(r'^\s*([A-Fa-f0-9]{24})\s*(?:/\*.*?\*/\s*)?=\s*\{\s*isa\s*=',text,re.M)
duplicates=[key for key,count in Counter(ids).items() if count>1]
if duplicates:raise SystemExit('Duplicate Xcode object identifiers: '+', '.join(duplicates))
print(f'Xcode project integrity passed: {len(ids)} unique object identifiers')
PY
