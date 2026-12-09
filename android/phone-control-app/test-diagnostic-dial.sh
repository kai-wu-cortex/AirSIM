#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
TASK_JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home}
OUT="$ROOT/build/diagnostic-dial-tests"
mkdir -p "$OUT"
"$TASK_JAVA_HOME/bin/javac" --release 17 -d "$OUT" \
 "$ROOT/src/com/airsim/phonecontrol/DiagnosticExportFiles.java" \
 "$ROOT/src/com/airsim/phonecontrol/LocalDialFeedback.java" \
 "$ROOT/test/com/airsim/phonecontrol/DiagnosticAndDialTests.java"
"$TASK_JAVA_HOME/bin/java" -cp "$OUT" com.airsim.phonecontrol.DiagnosticAndDialTests
