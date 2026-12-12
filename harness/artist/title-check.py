#!/usr/bin/env python3
"""Run the artist name's centred layout (main.m's verify-title) for a short and a long name, left to right and right
to left, with round Play and the capsule, on an iPhone 17 Pro simulator of the run's own, made for it and deleted after
it. --screenshots <dir> keeps each case's screenshot there as artist-title-<case>.png. Exits nonzero when a case fails."""
import argparse
from contextlib import ExitStack
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
SHORT, LONG = "Shawn Mendes", "Wolfgang Amadeus Mozart"
RTL = ["rtl", "-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES"]
# name, artist, round Play, extra launch arguments
CASES = [
    ("short", SHORT, "NO", []),
    ("long", LONG, "YES", []),
    ("short-rtl", SHORT, "YES", RTL),
    ("long-rtl", LONG, "NO", RTL),
]


def run(*args, **kwargs):
    return subprocess.run(args, check=True, text=True, **kwargs)


def check_case(device, case, artist, round_play, extra, screenshots):
    env = dict(os.environ, SIMCTL_CHILD_HARNESS_ARTIST=artist)
    process = subprocess.Popen([
        "xcrun", "simctl", "launch", "--console", "--terminate-running-process",
        device, "com.vojta.artistharness", "verify-title", *extra,
        "-spotifyglass.redesign.artist.roundPlay", round_play,
        "-spotifyglass.redesign.artist.logo", "NO",
        "-spotifyglass.redesign.artist.motion", "NO"],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env)
    log = []
    for line in process.stdout:
        log.append(line)
        if "[harness] SHOT artist-title" in line and screenshots:
            run("xcrun", "simctl", "io", device, "screenshot", str(screenshots / f"artist-title-{case}.png"))
    code = process.wait(timeout=60)
    text = "".join(log)
    print(text, flush=True)
    if code or "[harness] PASS artist title" not in text or "[harness] FAIL" in text:
        raise RuntimeError(f"artist title {case} failed ({code})")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--screenshots", type=Path)
    parser.add_argument("--logos", action="store_true")
    parser.add_argument("--mutation", action="store_true", help="verify each logo UI fault against its own assertion")
    parser.add_argument("--app", type=Path)
    args = parser.parse_args()
    if args.mutation and (not args.logos or args.app):
        parser.error("--mutation requires --logos and builds its own app")
    if args.screenshots:
        args.screenshots.mkdir(parents=True, exist_ok=True)
    failed = []
    with ExitStack() as stack:
        workspace = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="artist-title-")))
        env = dict(os.environ, HARNESS_BUILD_DIR=str(workspace / "build"))
        if not args.app and not args.mutation:
            run("sh", str(ROOT / "harness/artist/build.sh"), env=env, cwd=ROOT)
        runtimes = json.loads(subprocess.check_output(
            ["xcrun", "simctl", "list", "runtimes", "available", "-j"], text=True))
        runtime = next(r["identifier"] for r in runtimes["runtimes"] if r["platform"] == "iOS")
        simulator = runpy.run_path(str(ROOT / "harness/sim-pool.py"))["simulator"]
        device = stack.enter_context(simulator("create", "Artist title check",
                                              "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro", runtime))
        app = str(args.app or workspace / "build/ArtistHarness.app")
        if not args.mutation:
            run("xcrun", "simctl", "install", device, app)
        if args.logos:
            mutants = [
                ("Kit/SGRHeaderInfo.m", "HARNESS_HEADER_INFO_SOURCE", "BOOL ink = visibleInk(", "BOOL ink = _titleImage != nil || visibleInk(", "clipped artwork replaced visible artist name"),
                ("Kit/SGRHeaderInfo.m", "HARNESS_HEADER_INFO_SOURCE", "BOOL ink = visibleInk(",
                 "LogoLayout l = logoLayout(_titleImage.size, _ink, _adjustments, text); "
                 "CGRect marked = CGRectApplyAffineTransform(_ink, CGAffineTransformMake(l.pixels.size.width,0,0,l.pixels.size.height,l.pixels.origin.x,l.pixels.origin.y)); "
                 "BOOL ink = CGRectContainsRect((CGRect){CGPointZero,l.slot}, marked) || visibleInk(",
                 "subpixel alpha replaced the visible artist name"),
                ("Artist/ArtistHeader.x", "HARNESS_HEADER_SOURCE",
                 "CGFloat extra = tabs ? MAX(0, round(targetArt + belowArt - nativeH)) : 0;",
                 "CGFloat extra = 0;", "tabs shift missed"),
                ("Artist/ArtistLogoEditor.m", "HARNESS_EDITOR_SOURCE", "if (!_edit.revisionID) { [self close]; return; }", "", "current Automatic wrote a new choice"),
                ("Artist/ArtistLogoEditor.m", "HARNESS_EDITOR_SOURCE", "- (void)automatic {", "- (void)automatic { if (_edit && !_edit.revisionID) { [self close]; return; }", "stale Automatic silently closed"),
                ("Artist/ArtistLogoEditor.m", "HARNESS_EDITOR_SOURCE", "if (self.edit.superseded) { [self menu];", "if (NO) { [self menu];", "metadata-retired draft opened"),
            ]
            for i, case in enumerate(mutants if args.mutation else [[], RTL]):
                if i:
                    run("xcrun", "simctl", "uninstall", device, "com.vojta.artistharness")
                direction = case
                if args.mutation:
                    path, key, before, after, expected = case
                    source = ROOT / "tweak/Sources/Redesigned" / path
                    text = source.read_text()
                    if text.count(before) != 1:
                        raise RuntimeError(f"{expected}: mutation site changed")
                    mutated = workspace / source.name
                    mutated.write_text(text.replace(before, after))
                    run("sh", str(ROOT / "harness/artist/build.sh"), env={**env, key: str(mutated)}, cwd=ROOT)
                    direction = []
                if args.mutation or i:
                    run("xcrun", "simctl", "install", device, app)
                result = run("xcrun", "simctl", "launch", "--console", device, "com.vojta.artistharness", "verify-logos", *direction,
                             "-spotifyglass.redesign.artist.logo", "NO", "-spotifyglass.redesign.artist.motion", "NO",
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120,
                             env=dict(os.environ, SIMCTL_CHILD_HARNESS_ARTIST=LONG if direction else SHORT))
                print(result.stdout)
                if args.mutation:
                    if not any("[harness] FAIL" in line and expected in line for line in result.stdout.splitlines()):
                        raise RuntimeError(f"mutation missed its assertion: {expected}")
                    print("Mutation caught: " + expected)
                    continue
                if "[harness] PASS artist logos" not in result.stdout or "[harness] FAIL" in result.stdout:
                    raise RuntimeError("missing artist logo result")
            return
        for case, artist, round_play, extra in CASES:
            try:
                check_case(device, case, artist, round_play, extra, args.screenshots)
            except RuntimeError as error:
                failed.append(str(error))
    if failed:
        raise SystemExit("\n".join(failed))
    print("[harness] PASS artist title: " + ", ".join(case for case, *_ in CASES))


if __name__ == "__main__":
    main()
