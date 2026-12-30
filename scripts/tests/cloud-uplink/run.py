#!/usr/bin/env python3
"""Replay synthetic iPhone uplink through local workerd into Android's real queue."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

here = Path(__file__).resolve().parent
root = here.parents[2]
worker = root / "push-relay-worker"
android = root / "android/phone-control-app/src/com/airsim/phonecontrol"
jdk = Path(os.environ.get("JAVA_HOME", "/opt/homebrew/opt/openjdk/libexec/openjdk.jdk/Contents/Home"))
source = (root / "iOS/AirSIM/IPhoneCloudCallSession.swift").read_text()
start = source.index("struct CloudPCMUplinkSendQueue {")
end = source.index("\n}", start) + 2

with tempfile.TemporaryDirectory(prefix="airsim-uplink-") as tmp:
    work = Path(tmp)

    def run(*args):
        subprocess.run(args, cwd=work, check=True, timeout=120)

    # Use the production queue unchanged. The harness supplies the timer and
    # socket completion events with a deterministic clock.
    (work / "main.swift").write_text("import Foundation\n" + source[start:end] + "\n"
                                    + (here / "Timeline.swift").read_text())
    run("swiftc", "main.swift", "-o", "timeline")
    run("./timeline")
    shutil.copyfile(here / "relay.mjs", work / "relay.mjs")
    (work / "node_modules").symlink_to(worker / "node_modules", target_is_directory=True)
    run("node", "relay.mjs", worker / "src")
    java = jdk / "bin/java" if (jdk / "bin/java").is_file() else "java"
    javac = jdk / "bin/javac" if (jdk / "bin/javac").is_file() else "javac"
    run(javac, "--release", "17", "-d", ".", android / "CloudPCMAudioQueue.java", here / "Replay.java")
    run(java, "-cp", ".", "com.airsim.phonecontrol.Replay", *sorted(work.glob("android-*")))
