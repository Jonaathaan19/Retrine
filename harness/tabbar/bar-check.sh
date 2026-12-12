#!/bin/sh
# The tabs' glyphs and the now playing card's edges (README, `glyphs` and `edges`) in an iOS simulator of the run's
# own, made for the run and deleted after it, plus `symbols` (Apple symbols), `audit` (single-tab minimizing and a
# tab's icon view replaced), `search` (Search on the minimized bar's trailing circle, search.m) and `states` (what an
# earlier state leaves on the bar).
# Exits nonzero on the first failed check.
#     THEOS=$HOME/theos OUT=/tmp/<dir> ./bar-check.sh
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OUT=${OUT:-$HERE/build}
OUT=$OUT sh "$HERE/build.sh"

TYPE=$(xcrun simctl list devicetypes | sed -n 's/.*(\(com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro\))$/\1/p' | head -1)
RUNTIME=$(xcrun simctl list runtimes available | sed -n 's/.* - \(com.apple.CoreSimulator.SimRuntime.iOS-[0-9-]*\)$/\1/p' | tail -1)
UDID=
trap 'if [ -n "$UDID" ]; then python3 "$HERE/../sim-pool.py" release "$UDID"; fi' EXIT
UDID=$(python3 "$HERE/../sim-pool.py" create "TabBarHarness-$$" "$TYPE" "$RUNTIME")
xcrun simctl install "$UDID" "$OUT/TabBarHarness.app"

# A launch that ends itself: the line it must print.
run() {
    expected=$1
    shift
    xcrun simctl launch --console-pty --terminate-running-process "$UDID" com.vojta.tabbarharness "$@" > "$OUT/run.log" 2>&1 || true
    grep '\[harness\] \(PASS\|FAIL\)' "$OUT/run.log" || true
    grep -q "$expected" "$OUT/run.log" || { echo "FAILED: $*"; exit 1; }
}

run "PASS all glyphs" glyphs
run "PASS unsupported forwarding" unsupported-tap
run "PASS bar minimized" reparent-fling
run "PASS wrapper moved" reparent-drag
run "PASS all glyphs" glyphs swift
run "PASS all symbols" symbols
run "PASS hold on Home only" symbols hold
run "PASS hold on Home only" symbols hold rtl
run "PASS single-tab minimization" audit
run "PASS all edges" none edges three
run "PASS all edges" none edges one
run "PASS all edges" none edges
run "PASS all edges" split edges
run "PASS all edges" split2 edges
run "PASS all edges" jam edges
run "PASS all edges" none edges regular
run "PASS all edges" none edges rtl
run "PASS all search" search
run "PASS all search" search find
run "PASS all search" search labels
run "PASS all search" search middle
run "PASS all search" search middle labels
run "PASS all search" search splitcreate
run "PASS all search" search nosearch
run "PASS all search" search own
run "PASS all search" search leaves
run "PASS all states" states
run "PASS all states" states split
HARNESS_COMPOSED=1 OUT="$OUT/composed" sh "$HERE/build.sh"
xcrun simctl install "$UDID" "$OUT/composed/TabBarHarness.app"
run "PASS launch with four visible glyphs" launch
run "PASS launch with four visible glyphs" launch late-ink
run "PASS launch with four visible glyphs" launch replace-search
run "PASS launch with four visible glyphs" launch unlabeled
run "PASS Search replaced during glyph drawing" launch reentrant
run "PASS detached and replaced stock bars" launch replace-bar
run "PASS composed organizer" organizer
run "PASS live titles and editor observation" observation
run "PASS renamed Korean Search" organizer korean
run "PASS renamed Korean Search" organizer korean find
run "PASS hold on Home only" organizer hold
echo "PASS tab bar glyph, edge, Search and state checks"
