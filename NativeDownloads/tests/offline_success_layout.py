from dataclasses import replace
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from generate_target import layout_headers
from pixie_target import V9202


class GuardBounds(unittest.TestCase):
    def test_reject_unsafe_window_lengths(self):
        for name, lengths in (("layout0", (0, 41)), ("layout1", (0, 41)),
                              ("layout2", (11, 13)), ("layout3", (11, 13))):
            for length in lengths:
                with self.subTest(window=name, length=length):
                    windows = tuple((key, addr, bytes(length) if key == name else code)
                                    for key, addr, code in V9202.export_windows)
                    with self.assertRaisesRegex(ValueError, f"{name} guard"):
                        layout_headers(replace(V9202, export_windows=windows))


if __name__ == "__main__":
    unittest.main()
