#!/usr/bin/env python3
"""Run the artist hidden releases contract (hidden-releases-check.h) on a disposable simulator."""
from contextlib import ExitStack
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def run(*args, **kwargs):
    return subprocess.run(args, check=True, text=True, **kwargs)


def main():
    with ExitStack() as stack:
        workspace = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="artist-hidden-releases-")))
        run("sh", str(ROOT / "harness/artist/build.sh"), env=dict(os.environ, HARNESS_BUILD_DIR=str(workspace)), cwd=ROOT)
        runtimes = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "runtimes", "available", "-j"], text=True))
        runtime = next(r["identifier"] for r in runtimes["runtimes"] if r["platform"] == "iOS")
        simulator = runpy.run_path(str(ROOT / "harness/sim-pool.py"))["simulator"]
        device = stack.enter_context(simulator("create", "Artist hidden releases check",
                                              "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro", runtime))
        run("xcrun", "simctl", "install", device, str(workspace / "ArtistHarness.app"))
        result = subprocess.run([
            "xcrun", "simctl", "launch", "--console", "--terminate-running-process", device, "com.vojta.artistharness",
            "verify-hidden-releases", "-AppleLanguages", "(en)",
            "-spotifyglass.redesign.artist.logo", "NO", "-spotifyglass.redesign.artist.motion", "NO"],
            capture_output=True, text=True, timeout=120)
        log = result.stdout + result.stderr
        print(log, flush=True)
        if result.returncode or "[harness] PASS artist hidden releases:" not in log or "[harness] FAIL" in log:
            raise SystemExit(f"hidden releases check failed ({result.returncode})")


if __name__ == "__main__":
    main()
