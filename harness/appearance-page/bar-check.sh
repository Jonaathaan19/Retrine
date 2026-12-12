#!/bin/sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d)
device=
trap 'if [ -n "$device" ]; then python3 "$here/../sim-pool.py" release "$device"; fi; rm -rf "$out"' EXIT
OUT="$out/app" sh "$here/build.sh"
/usr/libexec/PlistBuddy -c 'Add :UIDesignRequiresCompatibility bool true' "$out/app/AppearancePageHarness.app/Info.plist"
runtime=$(xcrun simctl list runtimes available -j | python3 -c 'import json,sys; print(max((r for r in json.load(sys.stdin)["runtimes"] if r["platform"] == "iOS"), key=lambda r: tuple(map(int,r["version"].split("."))))["identifier"])')
device=$(python3 "$here/../sim-pool.py" create "RetrinePageBar-$$" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro "$runtime")
xcrun simctl install "$device" "$out/app/AppearancePageHarness.app"
python3 -B "$here/../sim-launch.py" "$device" com.vojta.appearancepageharness floating-bar -harness.below26 YES -spotifyglass.redesign YES -spotifyglass.redesign.untested YES
python3 -B "$here/../sim-launch.py" "$device" com.vojta.appearancepageharness floating-bar -harness.below26 YES -spotifyglass.redesign YES -spotifyglass.redesign.untested YES -spotifyglass.redesign.legacyglass YES
python3 -B "$here/../sim-launch.py" "$device" com.vojta.appearancepageharness header-back -harness.below26 YES -spotifyglass.redesign YES -spotifyglass.redesign.untested YES -spotifyglass.redesign.legacyglass YES
