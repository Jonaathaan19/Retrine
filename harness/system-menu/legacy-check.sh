#!/bin/sh
set -eu
here=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/retrine-dropdown.XXXXXX")
device=
cleanup() {
    if [ -n "$device" ]; then xcrun simctl shutdown "$device"; xcrun simctl delete "$device"; fi
    rm -rf "$work"
}
trap cleanup EXIT
HARNESS_BUILD_DIR="$work/build" sh "$here/build.sh"
device=$(xcrun simctl create "RetrineDropdown-$$" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro com.apple.CoreSimulator.SimRuntime.iOS-26-5)
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$work/build/SystemMenuHarness.app"
python3 - "$device" <<'PY'
import subprocess, sys
for args in (["create"], ["layout-open"], *(
    ["-harness.below26", "YES", "-spotifyglass.redesign.untested", "YES", scenario]
    for scenario in ("legacy-create", "legacy-create-deferred", "legacy-create-replace", "legacy-create-naming",
                     "legacy-create-direct-naming", "legacy-create-direct-wrapped-naming", "legacy-create-direct-hold",
                     "legacy-create-direct-interrupt", "legacy-create-self-dismiss", "legacy-replace", "cover-repeat")
)):
    try:
        result = subprocess.run(["xcrun", "simctl", "launch", "--console", sys.argv[1],
                                 "com.retrine.systemmenuharness", *args], stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, timeout=45)
    except subprocess.TimeoutExpired as timeout:
        sys.exit(f"{args[-1]} timed out:\n{(timeout.stdout or b'').decode(errors='replace')}")
    log = result.stdout
    if result.returncode or "[harness] FAIL" in log or "[harness] done" not in log:
        sys.exit(log)
    print("PASS", args[-1])
PY
