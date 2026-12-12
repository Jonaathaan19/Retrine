#!/bin/sh
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/legacy-tabs.XXXXXX")
device=
cleanup() {
    if [ -n "$device" ]; then python3 "$here/../sim-pool.py" release "$device"; fi
    rm -rf "$work"
}
trap cleanup EXIT
xcrun clang -fobjc-arc -framework Foundation -I"$here/../../tweak/Sources/Redesigned/Navbar" "$here/legacy-geometry.m" -o "$work/geometry"
"$work/geometry"
HARNESS_LEGACY=1 HARNESS_COMPOSED=1 OUT="$work/build" sh "$here/build.sh"
device=$(python3 "$here/../sim-pool.py" create "LegacyTabs-$$" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro com.apple.CoreSimulator.SimRuntime.iOS-26-5)
xcrun simctl install "$device" "$work/build/TabBarHarness.app"
python3 - "$device" <<'PY'
import subprocess, sys
for args in [('trio','material'), ('single',), ('five',), ('regular','five','material'), ('five','opaque'), ('five','material','opaque')]:
    r = subprocess.run(['xcrun','simctl','launch','--console',sys.argv[1],'com.vojta.tabbarharness','legacy',*args],
                       stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=45,text=True)
    if r.returncode or '[harness] PASS forced Legacy' not in r.stdout:
        sys.exit(r.stdout)
    print('PASS forced Legacy:',*args)
PY
