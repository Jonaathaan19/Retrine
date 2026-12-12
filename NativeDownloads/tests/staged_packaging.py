"""Exercise the staged app and standalone IPA interfaces without a device."""
import json
import os
import plistlib
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[2]
BUILDER = ROOT / "NativeDownloads/tools/build_retrine_9190.py"
SCRIPTS = ROOT / "scripts"
PREFIX = "Payload/Spotify.app/"
SOURCE = Path(os.environ.get("RETRINE_TEST_IPA", ROOT / "ipa/Spotify-9.2.2.ipa"))


class StagedPackaging(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        self.app = self.root / "Spotify.app"
        self.app.mkdir()
        self.ipa = self.root / "result.ipa"
        (self.app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "Spotify"}))
        host = self.app / "Spotify"
        host.write_bytes(struct.pack("<8I", 0xfeedfacf, 0x100000c, 0, 2, 0, 0, 0, 0))
        host.chmod(0o755)

    def package(self, umask=-1):
        subprocess.run([sys.executable, "-B", BUILDER, self.app, "--package-only",
                        "--output", self.ipa, "--check-packaged-host"], check=True, umask=umask)

    def test_published_archive_respects_umask(self):
        for mask, expected in ((0o022, 0o644), (0o027, 0o640)):
            with self.subTest(mask=mask):
                self.package(umask=mask)
                self.assertEqual(self.ipa.stat().st_mode & 0o777, expected)

    @unittest.skipUnless(SOURCE.is_file(), "requires a supported decrypted Spotify IPA via RETRINE_TEST_IPA")
    def test_retrine_dylib_replacement_is_executable_in_archive_and_app(self):
        with ZipFile(SOURCE) as source:
            for name in ("Info.plist", "Spotify", "Frameworks/SpotifyShared.framework/SpotifyShared"):
                path = self.app / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(source.read(PREFIX + name))
        member = "Frameworks/spotifyglass.dylib"
        original = self.app / member
        original.write_bytes(b"old dylib")
        original.chmod(0o755)
        self.package()
        replacement = self.root / "replacement.dylib"
        marker = b"Retrine.Album.Download"
        subprocess.run(["xcrun", "--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios16.0",
                        "-dynamiclib", "-x", "c", "-", "-o", replacement],
                       input=b'const char title[] = "' + marker + b'";', check=True)
        subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", replacement], check=True)
        output = self.root / "replaced.ipa"
        for source, options in ((self.ipa, ["--output", output]), (self.app, ["--in-place"])):
            with self.subTest(source=source.name):
                subprocess.run([sys.executable, "-B", BUILDER, source, "--retrine-dylib", replacement,
                                *options], check=True, stdout=subprocess.DEVNULL)
                if source == self.ipa:
                    with ZipFile(output) as archive:
                        data = archive.read(PREFIX + member)
                        mode = archive.getinfo(PREFIX + member).external_attr >> 16
                else:
                    data = original.read_bytes()
                    mode = original.stat().st_mode
                self.assertIn(marker, data)
                self.assertEqual(mode & 0o111, 0o111)

    def test_rejected_host_retains_previous_archive_and_cleans_staging(self):
        self.ipa.write_bytes(b"previous complete output")
        (self.app / "Spotify").write_bytes(b"not a Mach-O")
        with self.assertRaises(subprocess.CalledProcessError):
            self.package()
        self.assertEqual(self.ipa.read_bytes(), b"previous complete output")
        self.assertEqual(set(self.root.iterdir()), {self.app, self.ipa})

    def test_helpers_preserve_host_metadata_on_folder_and_archive(self):
        for name in ("PlugIns/Widget.appex", "Watch/Standalone.appex", "Watch/PlugIns/other"):
            path = self.app / name
            path.mkdir(parents=True)
            (path / "binary").touch()
        ko = self.app / "ko.lproj"
        ko.mkdir()
        (ko / "InfoPlist.strings").write_bytes(plistlib.dumps({"existing": "yes"}, fmt=plistlib.FMT_BINARY))
        host = self.app / "Metadata.appintents"
        host.mkdir()
        (host / "extract.actionsdata").write_text('{"actions":["host"]}')
        ours = self.root / "added"
        ours.mkdir()
        (ours / "extract.actionsdata").write_text('{"actions":["extension"]}')
        self.package()
        for target in (self.app, self.ipa):
            with self.subTest(target=target.name):
                for script, arguments in (
                    ("patch-infoplist-ko.py", [PREFIX]),
                    ("merge-appintents.py", [PREFIX, ours]),
                    ("spotify-transport-scan.py", ["--check-packaged-host"]),
                ):
                    subprocess.run([sys.executable, "-B", SCRIPTS / script, target, *arguments], check=True)
                subprocess.run(["bash", SCRIPTS / "remove-plugins.sh", target], check=True)
                if target == self.app:
                    names = [p.relative_to(target).as_posix() for p in target.rglob("*")]
                    strings = (ko / "InfoPlist.strings").read_bytes()
                    actions = (host / "extract.actionsdata").read_bytes()
                else:
                    with ZipFile(target) as archive:
                        names = archive.namelist()
                        strings = archive.read(PREFIX + "ko.lproj/InfoPlist.strings")
                        actions = archive.read(PREFIX + "Metadata.appintents/extract.actionsdata")
                self.assertFalse(any("PlugIns" in n or ".appex" in n for n in names))
                self.assertEqual(json.loads(actions)["actions"], ["host", "extension"])
                data = plistlib.loads(strings)
                self.assertEqual(data["existing"], "yes")
                self.assertTrue(data["NSMotionUsageDescription"])
                self.assertTrue(data["NSLocalNetworkUsageDescription"])

    def test_published_archive_is_unique_intact_and_executable(self):
        self.package()
        with ZipFile(self.ipa) as archive:
            self.assertIsNone(archive.testzip())
            self.assertCountEqual(archive.namelist(), [PREFIX + "Info.plist", PREFIX + "Spotify"])
            self.assertTrue(archive.getinfo(PREFIX + "Spotify").external_attr >> 16 & 0o111)


if __name__ == "__main__":
    unittest.main()
