#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OUT="$ROOT/build/jvm-test/wechat"
JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home}
mkdir -p "$OUT"
"$JAVA_HOME/bin/javac" --release 17 -d "$OUT" -sourcepath "$ROOT/test/wechat:$ROOT/src:$ROOT/test" \
    "$ROOT/test/com/airsim/phonecontrol/WeChatHandoffTests.java"
"$JAVA_HOME/bin/java" -cp "$OUT" com.airsim.phonecontrol.WeChatHandoffTests
