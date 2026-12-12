#!/usr/bin/env python3
"""Localize overlay permission prompts in all Korean InfoPlist.strings.

Usage: patch-infoplist-ko.py <ipa|app> <Payload/X.app/> [original-ipa]
Pass the original IPA after injection: the overlay may already have supplied
the otherwise absent local-network description in the output's Info.plist.
Adapted from SUB2-8687/vitrine (GPL-3).
"""
import json
from contextlib import ExitStack
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import zipfile

MOTION = ("AirPods 제스처와 공간 음성은 회원님의 머리 움직임을 읽습니다. 고개를 두 번 끄덕여 노래에 좋아요를 표시하고, "
          "고개를 저어 건너뛰며, 회원님이 고개를 돌려도 노래방 기능의 목소리가 정면에 머물 수 있습니다.")
LOCAL_NET = "Spotify Connect 및 Cast에 사용할 주변 스피커와 기기를 찾습니다."


def patch(ipa, app_dir, original):
    if not re.fullmatch(r"Payload/[^/]+\.app/", app_dir):
        raise ValueError("app directory must be Payload/<name>.app/")
    with ExitStack() as stack:
        def root(path):
            if Path(path).is_dir():
                return Path(path)
            return zipfile.Path(stack.enter_context(zipfile.ZipFile(path)), app_dir)

        app = root(ipa)
        info = plistlib.loads((root(original) / "Info.plist").read_bytes())
        targets = sorted(d.name for d in app.iterdir()
                         if d.is_dir() and re.fullmatch(r"ko.*\.lproj", d.name))
        if not targets:
            print("warning: app has no Korean localization; permission prompts unchanged", file=sys.stderr)
            return
        output = {}
        for locale in targets:
            member = f"{locale}/InfoPlist.strings"
            path = app / member
            raw = path.read_bytes() if path.exists() else b""
            binary = raw.startswith(b"bplist")
            if binary:
                data = plistlib.loads(raw)
            elif raw:
                # Apple's parser accepts UTF-16 and OpenStep strings too; never
                # recover a partial table from malformed input.
                xml = subprocess.run(["plutil", "-convert", "xml1", "-o", "-", "--", "-"],
                                     input=raw, capture_output=True, check=True).stdout
                data = plistlib.loads(xml)
            else:
                data = {}
            if not isinstance(data, dict):
                raise ValueError(f"{member}: expected a strings dictionary")
            data["NSMotionUsageDescription"] = MOTION
            # Keep Spotify's localized wording even if its base plist lacks it.
            if not info.get("NSLocalNetworkUsageDescription") and not data.get("NSLocalNetworkUsageDescription"):
                data["NSLocalNetworkUsageDescription"] = LOCAL_NET
            if binary:
                output[member] = plistlib.dumps(data, fmt=plistlib.FMT_BINARY)
            else:
                output[member] = ("\n".join(
                    f"{json.dumps(k, ensure_ascii=False)} = {json.dumps(v, ensure_ascii=False)};"
                    for k, v in data.items()) + "\n").encode("utf-8")
    with ExitStack() as stack:
        directory = Path(ipa)
        if not directory.is_dir():
            tmp = stack.enter_context(tempfile.TemporaryDirectory())
            directory = Path(tmp, app_dir)
        for member, blob in output.items():
            path = directory / member
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(blob)
        if not Path(ipa).is_dir():
            subprocess.run(["zip", "-q", str(Path(ipa).resolve()), *(app_dir + m for m in output)],
                           cwd=tmp, check=True)
    for member in output:
        print(f"    {member}: Korean permission prompts updated")


if __name__ == "__main__":
    if len(sys.argv) not in (3, 4):
        sys.exit(__doc__)
    patch(sys.argv[1], sys.argv[2], sys.argv[3] if len(sys.argv) == 4 else sys.argv[1])
