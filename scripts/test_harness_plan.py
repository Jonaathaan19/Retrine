import importlib.util
import io
import json
import os
import plistlib
import signal
import subprocess
import sys
import threading
import time
from contextlib import nullcontext, redirect_stdout
from pathlib import Path
from tempfile import TemporaryDirectory
from types import MappingProxyType, SimpleNamespace
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("harness_plan", ROOT / "scripts/harness-plan.py")
planner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(planner)


class CrashDiagnostics(unittest.TestCase):
    def test_late_report_watch_is_bounded_and_only_for_possible_crashes(self):
        for name, status, publish, expect_report in [
            ("Fluid clips", -5, True, True), ("Fluid clips", 133, True, True),
            ("SponsorBlock screens", 1, True, True), ("Player visualizer shuffle and heat", 1, False, False),
            ("Fluid clips", 1, True, False),
        ]:
            with self.subTest(name=name, status=status), TemporaryDirectory() as home:
                reports = Path(home) / "Library/Logs/DiagnosticReports"
                reports.mkdir(parents=True)
                elapsed = 0.0

                def advance(seconds):
                    nonlocal elapsed
                    elapsed += seconds
                    self.assertLessEqual(elapsed, 10)
                    if publish and elapsed >= 3 and not (reports / "late.ips").exists():
                        (reports / "late.ips").write_text('{}\n{"procName":"LateApp"}')

                output = io.StringIO()
                with patch.dict(planner.os.environ, HOME=home, GITHUB_STEP_SUMMARY=""), \
                        patch.object(planner, "build_index", side_effect=AssertionError("cmd_run must not call build_index")), \
                        patch.object(planner, "check_preference_lock_coverage"), \
                        patch.object(planner, "harness_locks", return_value=nullcontext()), \
                        patch.object(planner, "run_harness", return_value=status), \
                        patch.object(planner.time, "monotonic", side_effect=lambda: elapsed), \
                        patch.object(planner.time, "sleep", side_effect=advance), redirect_stdout(output):
                    self.assertEqual(planner.cmd_run(SimpleNamespace(names=[name], shard="unit")), 1)
                self.assertEqual(output.getvalue().count("Process: LateApp"), int(expect_report))
                if expect_report:
                    self.assertLess(elapsed, 10)
                else:
                    self.assertEqual(elapsed, 0 if publish else 10)

    def test_failed_harness_prints_only_its_new_reports(self):
        with TemporaryDirectory() as home:
            reports = Path(home) / "Library/Logs/DiagnosticReports"
            reports.mkdir(parents=True)

            def report(name, triggered=False):
                body = {
                    "procName": name,
                    "exception": {"type": "EXC_BREAKPOINT", "signal": "SIGTRAP", "message": "fixture trap"},
                    "termination": {"namespace": "SIGNAL", "code": 5, "indicator": "Trace/BPT trap: 5"},
                    "usedImages": [{"name": "HarnessKit"}],
                    "threads": [{"frames": [{"symbol": "OtherThread"}]},
                                {"frames": [{"imageIndex": 0, "symbol": f"check{i}"} for i in range(16)]}],
                    "privateData": "not part of the summary",
                }
                if triggered:
                    body["threads"][1]["triggered"] = True
                else:
                    body["faultingThread"] = 1
                (reports / (name + ".ips")).write_text('{"bug_type":"309"}\n' + json.dumps(body))

            report("BeforeRun")
            entries = [dict(name=n, dir=n, run=n) for n in ("Pass", "Fail")]

            def run(command):
                if command == "Pass":
                    report("DuringSuccess")
                    return 0
                # Appending to an older report does not make it a new crash.
                with (reports / "BeforeRun.ips").open("a") as f:
                    f.write("\n")
                report("HostCrash")
                report("SimulatorCrash", triggered=True)
                return 1

            output = io.StringIO()
            with patch.dict(planner.os.environ, HOME=home, GITHUB_STEP_SUMMARY=""), \
                    patch.object(planner, "HARNESSES", entries), \
                    patch.object(planner, "build_index", side_effect=AssertionError("cmd_run must not call build_index")), \
                    patch.object(planner, "check_preference_lock_coverage"), \
                    patch.object(planner, "harness_locks", return_value=nullcontext()), \
                    patch.object(planner, "run_harness", side_effect=run), redirect_stdout(output):
                result = planner.cmd_run(SimpleNamespace(names=["Pass,Fail"], shard="unit"))
            self.assertEqual(result, 1)
            text = output.getvalue()
            for expected in ("HostCrash", "SimulatorCrash", "EXC_BREAKPOINT", "SIGTRAP",
                             "fixture trap", "Trace/BPT trap: 5", "HarnessKit", "check14"):
                self.assertIn(expected, text)
            for excluded in ("BeforeRun", "DuringSuccess", "OtherThread", "check15", "not part of the summary"):
                self.assertNotIn(excluded, text)
            self.assertEqual(len(list(reports.glob("*.ips"))), 4)


class BuildInputSelection(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.index = tuple(MappingProxyType({key: tuple(value) if isinstance(value, list) else value
                                            for key, value in entry.items()})
                          for entry in planner.build_index())

    def test_local_cover_election_inputs(self):
        for name in ("Kit/SGRAnimatedCovers.m", "Kit/SGRPlayingBarsView.m", "Kit/SGRHeaderClip.m", "Library/LibraryRows.x",
                     "NowPlayingBar/NowPlayingBar.x", "Player/PlayerQueue.m", "Player/PlayerMorph.x"):
            selected, _, _ = planner.plan(self.index, ["tweak/Sources/Redesigned/" + name], False)
            self.assertIn("Local cover election", {entry["name"] for entry in selected}, name)

    def test_artist_logo_choices_inputs_independently_select_host_check(self):
        groups = {
            "tweak/Sources/Shared/AnimatedArtwork": ["SGArtistLogos.h", "SGArtistLogos.m", "SGArtistLogoMedia.h", "SGArtistLogoMedia.m"],
            "tweak/Sources/Redesigned/Artist": ["ArtistLogoBinding.h", "ArtistLogoBinding.m"],
            "tweak/Sources/App/About": ["AboutSettings.m"],
            "harness/artist-logos": ["check.py", "check.m"],
        }
        for directory, files in groups.items():
            for filename in files:
                path = f"{directory}/{filename}"
                with self.subTest(path=path):
                    selected, _, _ = planner.plan(self.index, [path], False)
                    self.assertIn("Artist logo choices", {entry["name"] for entry in selected})

    def test_artist_logo_editor_inputs_independently_select_its_simulator(self):
        groups = {
            "tweak/Sources/Redesigned/Artist": ["ArtistHeader.x", "ArtistLogoBinding.h", "ArtistLogoBinding.m", "ArtistLogoEditor.m"],
            "tweak/Sources/Redesigned/Kit": ["SGRHeaderInfo.h", "SGRHeaderInfo.m"],
            "tweak/Sources/Shared/AnimatedArtwork": ["SGArtistLogos.h", "SGArtistLogos.m", "SGArtistLogoMedia.h", "SGArtistLogoMedia.m"],
            "harness/artist": ["build.sh", "main.m", "logo-check.h", "logo-editor-fixture.m", "title-check.py"],
        }
        for directory, files in groups.items():
            for filename in files:
                path = f"{directory}/{filename}"
                with self.subTest(path=path):
                    selected, _, _ = planner.plan(self.index, [path], False)
                    self.assertIn("Artist logo editor", {entry["name"] for entry in selected})

    def test_layout_hooks_select_their_catalyst_checks(self):
        for source, name in [
            ("Playlist/PlaylistRows.x", "Playlist chip row"),
            ("Kit/SGRPlayingBarsView.m", "Page playing bars"),
            ("Kit/SGRPlayingBarsView.m", "Queue playing bars"),
            ("Player/PlayerLyricLine.x", "Player lyric preview margin"),
            ("Player/PlayerFooter.x", "Player lyric preview margin"),
        ]:
            with self.subTest(source=source):
                selected, _, _ = planner.plan(self.index, ["tweak/Sources/Redesigned/" + source], False)
                self.assertIn(name, {entry["name"] for entry in selected})

    def test_arrangement_changes_select_all_three_tab_consumers(self):
        selected, _, _ = planner.plan(self.index, ["tweak/Sources/Redesigned/Navbar/NavbarLayout.m"], False)
        self.assertLessEqual({"Tab organizer backup", "Tab organizer editor", "Tab bar rendering"}, {entry["name"] for entry in selected})

    def test_reading_source_does_not_compile_its_imports(self):
        for path, expected in [
            ("tweak/Sources/Redesigned/Lyrics/SGRKaraokeView.m", True),
            ("tweak/Sources/Redesigned/Lyrics/SGRKaraokeView.h", False),
        ]:
            with self.subTest(path=path):
                selected, _, _ = planner.plan(self.index, [path], False)
                self.assertEqual(expected, "Sing model-free" in {entry["name"] for entry in selected})

    def test_player_python_runner_keeps_its_compiled_inputs(self):
        paths = [
            "tweak/Sources/Redesigned/Player/PlayerMix.x",
            "tweak/Sources/Redesigned/Player/PlayerSettings.m",
            "tweak/Sources/Redesigned/Player/PlayerBackgroundSheet.m",
            "tweak/Sources/Redesigned/Player/PlayerControls.x",
            "tweak/Sources/Redesigned/Player/PlayerQueue.m",
            "tweak/Sources/Redesigned/Player/PlayerArtwork.x",
            "tweak/Sources/Redesigned/Player/PlayerCoverCD.m",
            "tweak/Sources/Shared/AutoMix/AutoMixSettings.m",
        ]
        for path in paths:
            with self.subTest(path=path):
                selected, _, _ = planner.plan(self.index, [path], False)
                self.assertLessEqual(
                    {"Player settings", "Player background sheet", "Player AutoMix UI", "Player CD cover"},
                    {entry["name"] for entry in selected},
                )


class SimulatorLifecycle(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.devices = self.home / "devices"
        self.devices.mkdir()
        (self.home / "apps").write_bytes(plistlib.dumps({
            "fixture": {"ApplicationType": "User"}, "system": {"ApplicationType": "System"},
        }))
        for tool, body in [("plutil", "cat"), ("sh", "exit 0"), ("xcrun", """
cd "$HOME/devices"
case "$2" in
    create) id=$(mktemp -d "$4-$5.XXXXXX"); echo "$id" ;;
    clone) test -d "$3"; mktemp -d clone.XXXXXX ;;
    list)
        case "$3" in
            runtimes) echo '{"runtimes":[{"isAvailable":true,"identifier":"com.apple.CoreSimulator.SimRuntime.iOS-26-5"}]}' ;;
            devices) echo '{"devices":{"ios":[{"name":"iPad Pro 13-inch (M5)","udid":"source"}]}}' ;;
        esac ;;
    bootstatus) mkdir "$3/booted" ;;
    install) test -d "$3/booted" ;;
    listapps) cat "$HOME/apps" ;;
    uninstall) rmdir "$3/$4" ;;
    ui) echo "$5" > "$3/$4" ;;
    delete) mv "$3" "$HOME/" ;;
    *) exit 2 ;;
esac
if [ "$2" = "${INTERRUPT_AT:-}" ]; then
    echo "$3" > "$HOME/interrupted"
    kill "-$INTERRUPT_SIGNAL" "$PPID"
fi
""")]:
            executable = self.home / tool
            executable.write_text("#!/bin/sh\nset -eu\n" + body)
            executable.chmod(0o700)
        env = patch.dict(os.environ, HOME=tmp.name, PATH=tmp.name + os.pathsep + os.environ["PATH"],
                         GITHUB_STEP_SUMMARY="", HARNESS_SIM_POOL="")
        env.start()
        self.addCleanup(env.stop)

    def run_scripts(self, *commands):
        entries = [dict(name=str(i), dir="pool", run=command, simulator=True)
                   for i, command in enumerate(commands)]
        with patch.object(planner, "HARNESSES", entries), patch.object(planner, "CRASH_REPORT_WAIT_SECONDS", 0), \
                redirect_stdout(io.StringIO()):
            return planner.main(["run", "--names", *(entry["name"] for entry in entries)])

    def test_reuse_booted_phone_only_after_container_and_ui_reset(self):
        acquire = 'set -e; id=$(python3 harness/sim-pool.py create Test phone ios); cd "$HOME/devices/$id"; '
        self.assertEqual(self.run_scripts(
            acquire + 'mkdir fixture; echo dark > appearance; echo enabled > increase_contrast; '
                      'echo accessibility-extra-extra-extra-large > content_size; echo "$id" > "$HOME/first"',
            acquire + 'test "$id" = "$(cat "$HOME/first")"; test -d booted; test ! -d fixture; '
                      'test "$(cat appearance)" = light; test "$(cat increase_contrast)" = disabled; '
                      'test "$(cat content_size)" = large'), 0)
        self.assertEqual(list(self.devices.iterdir()), [])

    def test_distinct_device_types_and_runtimes(self):
        self.assertEqual(self.run_scripts(*[
            f'python3 harness/sim-pool.py create Test {profile} >> "$HOME/ids"'
            for profile in ("phone ios", "tablet ios", "phone newer")
        ]), 0)
        self.assertEqual(len(set((self.home / "ids").read_text().splitlines())), 3)
        self.assertEqual(list(self.devices.iterdir()), [])

    def test_failed_and_interrupted_runs_delete_owned_devices(self):
        for ending, code in [("exit 1", 1), ("kill -TERM $PPID", 143), ("kill -INT $PPID", 130)]:
            with self.subTest(ending=ending):
                self.assertEqual(self.run_scripts(
                    'python3 harness/sim-pool.py create Test phone ios > "$HOME/id" && ' + ending), code)
                self.assertTrue((self.home / (self.home / "id").read_text().strip() / "booted").is_dir())
                self.assertEqual(list(self.devices.iterdir()), [])

    def test_standalone_owns_device_until_release(self):
        helper = [sys.executable, ROOT / "harness/sim-pool.py"]
        udid = subprocess.check_output([*helper, "create", "Test", "phone", "ios"], text=True).strip()
        self.assertTrue((self.devices / udid / "booted").is_dir())
        subprocess.run([*helper, "release", udid], check=True)
        self.assertEqual(list(self.devices.iterdir()), [])

    def check_standalone_interruptions(self, phase, commands):
        source = self.devices / "source"
        source.mkdir()
        for command in commands:
            for signum in (signal.SIGTERM, signal.SIGINT):
                with self.subTest(command=command, signum=signum):
                    result = subprocess.run([sys.executable, *command], cwd=ROOT, timeout=10,
                                            env=dict(os.environ, INTERRUPT_AT=phase,
                                                     INTERRUPT_SIGNAL=signum.name[3:]))
                    self.assertEqual(result.returncode, 128 + signum)
                    owned = (self.home / "interrupted").read_text().strip()
                    self.assertTrue((self.home / owned / "booted").is_dir())
                    self.assertEqual(list(self.devices.iterdir()), [source])
                    self.assertEqual(list(source.iterdir()), [])

    def test_standalone_helper_interrupt_during_boot_deletes_only_owned_device(self):
        self.check_standalone_interruptions("bootstatus", [
            ["harness/sim-pool.py", "create", "Test", "phone", "ios"],
            ["harness/sim-pool.py", "clone", "Test", "source"],
        ])

    def test_standalone_runner_interrupt_after_acquisition_deletes_only_owned_device(self):
        self.check_standalone_interruptions("install", [
            ["harness/page-zoom/check.py"],
            ["harness/player/ipad-check.py", "--screenshots", str(self.home / "frames")],
        ])


class ShardMatrix(unittest.TestCase):
    def test_full_matrix_balances_across_five_shards(self):
        entries = [dict(name=name, weight=weight, theos=name == "F")
                   for name, weight in zip("ABCDEF", (5, 4, 3, 2, 1, 1))]
        with patch.object(planner, "HARNESSES", entries):
            matrix = planner.shard_matrix(entries)
        self.assertEqual([(s["shard"], s["harnesses"], s["theos"]) for s in matrix], [
            ("1/5", "A", False), ("2/5", "B", False), ("3/5", "C", False),
            ("4/5", "D", False), ("5/5", "E,F", True),
        ])

    def test_all_simulator_harnesses_have_calibrated_weights(self):
        unweighted = [h["name"] for h in planner.HARNESSES
                      if h.get("simulator") is True and h.get("weight", 0) < 8]
        self.assertEqual(unweighted, [])


class ParallelExecution(unittest.TestCase):
    def test_parallel_host_harnesses_overlap_and_preserve_summary_and_blocks(self):
        entries = [
            {"name": "Alpha", "dir": "alpha-unique", "run": "alpha"},
            {"name": "Beta", "dir": "beta-unique", "run": "beta"},
        ]
        barrier = threading.Barrier(2, timeout=5)

        def fake_run(command, *, output=None, cancel_event=None):
            barrier.wait()
            if output is not None:
                output.write(f"line1-{command}\nline2-{command}\n".encode())
            return 0 if command == "alpha" else 1

        with TemporaryDirectory() as tmp:
            summary = Path(tmp) / "summary.md"
            reports = Path(tmp) / "Library/Logs/DiagnosticReports"
            reports.mkdir(parents=True)
            out = io.StringIO()
            with patch.dict(planner.os.environ, HOME=tmp, GITHUB_STEP_SUMMARY=str(summary)), \
                    patch.object(planner, "HARNESSES", entries), \
                    patch.object(planner, "build_index", side_effect=AssertionError("must not call build_index")), \
                    patch.object(planner, "check_preference_lock_coverage"), \
                    patch.object(planner, "harness_locks", return_value=nullcontext()), \
                    patch.object(planner, "run_harness", side_effect=fake_run), redirect_stdout(out):
                rc = planner.cmd_run(SimpleNamespace(names=["Alpha,Beta"], shard="1/2", jobs=2))
        self.assertEqual(rc, 1)
        text = out.getvalue()
        # Each harness's buffered lines appear contiguously between its own header and footer.
        self.assertIn("=== Alpha: alpha\nline1-alpha\nline2-alpha\n=== Alpha: PASS", text)
        self.assertIn("=== Beta: beta\nline1-beta\nline2-beta\n=== Beta: FAIL", text)
        # Summary preserves original chosen order: Alpha before Beta.
        alpha_row = text.index("| Alpha | PASS |")
        beta_row = text.index("| Beta | FAIL |")
        self.assertLess(alpha_row, beta_row)

    def test_parallel_host_harnesses_never_overlap_shared_locks(self):
        # Same directory (dir-same) and cross-directory shared preference domain (prefs + update -> prefs-check).
        entries = [
            {"name": "Same1", "dir": "same-dir", "run": "same1"},
            {"name": "Same2", "dir": "same-dir", "run": "same2"},
            {"name": "PrefA", "dir": "prefs", "run": "prefa"},
            {"name": "PrefB", "dir": "update", "run": "prefb"},
        ]
        lock = threading.Lock()
        active_by_cmd = set()
        overlaps = []

        def fake_run(command, *, output=None, cancel_event=None):
            with lock:
                for other in active_by_cmd:
                    overlaps.append(tuple(sorted((command, other))))
                active_by_cmd.add(command)
            time.sleep(0.08)
            with lock:
                active_by_cmd.remove(command)
            return 0

        with TemporaryDirectory() as tmp:
            reports = Path(tmp) / "Library/Logs/DiagnosticReports"
            reports.mkdir(parents=True)
            with patch.dict(planner.os.environ, HOME=tmp, GITHUB_STEP_SUMMARY=""), \
                    patch.object(planner, "HARNESSES", entries), \
                    patch.object(planner, "check_preference_lock_coverage"), \
                    patch.object(planner, "harness_locks", return_value=nullcontext()), \
                    patch.object(planner, "run_harness", side_effect=fake_run), redirect_stdout(io.StringIO()):
                rc = planner.cmd_run(SimpleNamespace(names=["Same1,Same2,PrefA,PrefB"], shard="unit", jobs=4))
        self.assertEqual(rc, 0)
        self.assertNotIn(("same1", "same2"), overlaps)
        self.assertNotIn(("prefa", "prefb"), overlaps)
        # Non-conflicting pairs (same-dir vs prefs/update) should overlap.
        self.assertTrue(any(pair[0].startswith("pref") and pair[1].startswith("same") for pair in overlaps))

    def test_simulator_harnesses_never_overlap_host_or_each_other(self):
        entries = [
            {"name": "Host1", "dir": "h1", "run": "h1"},
            {"name": "Sim1", "dir": "s1", "run": "s1", "simulator": True},
            {"name": "Host2", "dir": "h2", "run": "h2"},
            {"name": "Sim2", "dir": "s2", "run": "s2", "simulator": True},
        ]
        lock = threading.Lock()
        active = set()
        sim_overlaps = []

        def fake_run(command, *, output=None, cancel_event=None, pool=None):
            with lock:
                if command.startswith("s") or any(a.startswith("s") for a in active):
                    if active:
                        sim_overlaps.append((command, set(active)))
                active.add(command)
            time.sleep(0.05)
            with lock:
                active.remove(command)
            return 0

        with TemporaryDirectory() as tmp:
            reports = Path(tmp) / "Library/Logs/DiagnosticReports"
            reports.mkdir(parents=True)
            with patch.dict(planner.os.environ, HOME=tmp, GITHUB_STEP_SUMMARY=""), \
                    patch.object(planner, "HARNESSES", entries), \
                    patch.object(planner, "check_preference_lock_coverage"), \
                    patch.object(planner, "harness_locks", return_value=nullcontext()), \
                    patch.object(planner, "run_harness", side_effect=fake_run), redirect_stdout(io.StringIO()):
                rc = planner.cmd_run(SimpleNamespace(names=["Host1,Sim1,Host2,Sim2"], shard="unit", jobs=4))
        self.assertEqual(rc, 0)
        self.assertEqual(sim_overlaps, [])

    def test_parallel_sigterm_terminates_all_child_process_groups(self):
        with TemporaryDirectory() as tmp:
            pid_file = Path(tmp) / "pids.txt"
            driver = (
                "import importlib.util, sys\n"
                "from pathlib import Path\n"
                "from types import SimpleNamespace\n"
                f"spec = importlib.util.spec_from_file_location('hp', {str(ROOT / 'scripts/harness-plan.py')!r})\n"
                "hp = importlib.util.module_from_spec(spec)\n"
                "spec.loader.exec_module(hp)\n"
                f"cmd = 'sleep 30 & echo $! >> {str(pid_file)}; wait'\n"
                "hp.HARNESSES[:] = [\n"
                "  {'name': 'SleepA', 'dir': 'sig-a', 'run': cmd},\n"
                "  {'name': 'SleepB', 'dir': 'sig-b', 'run': cmd},\n"
                "]\n"
                "hp.check_preference_lock_coverage = lambda: None\n"
                "sys.exit(hp.cmd_run(SimpleNamespace(names=['SleepA,SleepB'], shard='sig', jobs=2)))\n"
            )
            env = dict(os.environ, HOME=tmp, GITHUB_STEP_SUMMARY="")
            proc = subprocess.Popen([sys.executable, "-c", driver], env=env,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            deadline = time.monotonic() + 5.0
            pids = []
            while time.monotonic() < deadline:
                if pid_file.exists():
                    lines = [line.strip() for line in pid_file.read_text().splitlines() if line.strip()]
                    if len(lines) >= 2:
                        pids = [int(p) for p in lines]
                        break
                time.sleep(0.05)
            self.assertEqual(len(pids), 2, "expected both child process groups to start")
            proc.send_signal(signal.SIGTERM)
            _, stderr = proc.communicate(timeout=10)
            self.assertEqual(proc.returncode, 128 + signal.SIGTERM)
            self.assertIn("SIGTERM", stderr)
            for pid in pids:
                with self.assertRaises(ProcessLookupError):
                    os.kill(pid, 0)

    def test_parallel_host_failure_does_not_claim_other_harness_crash_report(self):
        cases = [
            (
                "attributed",
                "crash-a-bin-2026-12-09.ips",
                {"procName": "crash-a-bin", "procPath": "/tmp/harness/crash-a/build/crash-a-bin"},
                "crash-a-bin",
                True,
            ),
            (
                "unattributed",
                "UnknownHelper-2026-12-09.ips",
                {"procName": "UnknownHelper"},
                "UnknownHelper",
                False,
            ),
        ]
        entries = [
            {"name": "CrashA", "dir": "crash-a", "run": "sh harness/crash-a/build.sh && harness/crash-a/build/crash-a-bin"},
            {"name": "FailB", "dir": "fail-b", "run": "sh harness/fail-b/build.sh && harness/fail-b/build/fail-b-bin"},
        ]
        for label, filename, payload, proc_name, expect_under_crasha in cases:
            with self.subTest(case=label), TemporaryDirectory() as tmp:
                reports = Path(tmp) / "Library/Logs/DiagnosticReports"
                reports.mkdir(parents=True)
                started = threading.Barrier(2, timeout=5)
                crash_written = threading.Event()
                failb_done = threading.Event()

                def fake_run(command, *, output=None, cancel_event=None):
                    started.wait()
                    if "crash-a" in command:
                        (reports / filename).write_text('{"bug_type":"309"}\n' + json.dumps(payload))
                        crash_written.set()
                        # Keep CrashA running until FailB finishes so FailB scans while the report is unclaimed.
                        failb_done.wait(timeout=5)
                        return 134
                    crash_written.wait(timeout=5)
                    return 1

                class NotifyBuffer(io.StringIO):
                    def write(self, s):
                        n = super().write(s)
                        if "=== FailB: FAIL" in self.getvalue():
                            failb_done.set()
                        return n

                out = NotifyBuffer()
                with patch.dict(planner.os.environ, HOME=tmp, GITHUB_STEP_SUMMARY=""), \
                        patch.object(planner, "HARNESSES", entries), \
                        patch.object(planner, "check_preference_lock_coverage"), \
                        patch.object(planner, "harness_locks", return_value=nullcontext()), \
                        patch.object(planner, "run_harness", side_effect=fake_run), \
                        patch.object(planner, "CRASH_REPORT_WAIT_SECONDS", 0.1), \
                        patch.object(planner, "CRASH_REPORT_QUIET_SECONDS", 0.02), \
                        patch.object(planner, "CRASH_REPORT_POLL_SECONDS", 0.01), \
                        redirect_stdout(out):
                    rc = planner.cmd_run(SimpleNamespace(names=["CrashA,FailB"], shard="unit", jobs=2))

                self.assertEqual(rc, 1)
                text = out.getvalue()
                self.assertEqual(text.count(f"Process: {proc_name}"), 1, text)
                failb_block = text.split("=== FailB: ", 1)[1].split("=== FailB: FAIL", 1)[0]
                self.assertNotIn("Crash report", failb_block)
                self.assertNotIn(proc_name, failb_block)
                crasha_block = text.split("=== CrashA: ", 1)[1].split("=== CrashA: FAIL", 1)[0]
                if expect_under_crasha:
                    self.assertIn(f"Process: {proc_name}", crasha_block)
                    self.assertNotIn("=== Unattributed crash reports:", text)
                else:
                    self.assertNotIn(proc_name, crasha_block)
                    self.assertIn("=== Unattributed crash reports:", text)

    def test_parallel_host_crash_prefers_harness_dir_over_shared_check_basename(self):
        entries = [
            {"name": "Preferences and counters", "dir": "prefs", "run": "sh harness/prefs/check.sh"},
            {"name": "Lyrics translation and AI", "dir": "lyrics-translation",
             "run": "sh harness/lyrics-translation/build.sh && harness/lyrics-translation/build/check --auto-retry-only"},
        ]
        with TemporaryDirectory() as tmp:
            reports = Path(tmp) / "Library/Logs/DiagnosticReports"
            reports.mkdir(parents=True)
            started = threading.Barrier(2, timeout=5)

            def fake_run(command, *, output=None, cancel_event=None):
                started.wait()
                if "harness/prefs/" in command:
                    payload = {"procName": "check", "procPath": "/tmp/repo/harness/prefs/build/check"}
                    (reports / "check-2026-12-09.ips").write_text('{"bug_type":"309"}\n' + json.dumps(payload))
                    return 134
                return 0

            out = io.StringIO()
            with patch.dict(planner.os.environ, HOME=tmp, GITHUB_STEP_SUMMARY=""), \
                    patch.object(planner, "HARNESSES", entries), \
                    patch.object(planner, "SHARED_PREFERENCE_DOMAINS", {}), \
                    patch.object(planner, "check_preference_lock_coverage"), \
                    patch.object(planner, "harness_locks", return_value=nullcontext()), \
                    patch.object(planner, "run_harness", side_effect=fake_run), \
                    patch.object(planner, "CRASH_REPORT_WAIT_SECONDS", 0.1), \
                    patch.object(planner, "CRASH_REPORT_QUIET_SECONDS", 0.02), \
                    patch.object(planner, "CRASH_REPORT_POLL_SECONDS", 0.01), \
                    redirect_stdout(out):
                rc = planner.cmd_run(SimpleNamespace(
                    names=["Preferences and counters,Lyrics translation and AI"], shard="unit", jobs=2,
                ))

        self.assertEqual(rc, 1)
        text = out.getvalue()
        self.assertEqual(text.count("Process: check"), 1, text)
        prefs_block = text.split("=== Preferences and counters: ", 1)[1].split("=== Preferences and counters: FAIL", 1)[0]
        lyrics_block = text.split("=== Lyrics translation and AI: ", 1)[1].split("=== Lyrics translation and AI: PASS", 1)[0]
        self.assertIn("Process: check", prefs_block)
        self.assertNotIn("Crash report", lyrics_block)
        self.assertNotIn("=== Unattributed crash reports:", text)

    def test_parallel_host_crash_without_birthtime_survives_coarse_mtime_lag(self):
        entries = [
            {"name": "CrashA", "dir": "crash-a", "run": "sh harness/crash-a/build.sh && harness/crash-a/build/crash-a-bin"},
            {"name": "FailB", "dir": "fail-b", "run": "sh harness/fail-b/build.sh && harness/fail-b/build/fail-b-bin"},
        ]
        with TemporaryDirectory() as tmp:
            reports = Path(tmp) / "Library/Logs/DiagnosticReports"
            reports.mkdir(parents=True)
            preexisting = reports / "BeforeRun-2026-12-09.ips"
            preexisting.write_text('{"bug_type":"309"}\n' + json.dumps({"procName": "BeforeRun"}))
            started = threading.Barrier(2, timeout=5)

            batch_started = 1_700_000_000.000
            worker_started = 1_700_000_000.004
            clock_ticks = iter((batch_started,))

            def fake_run(command, *, output=None, cancel_event=None):
                started.wait()
                if "crash-a" in command:
                    with preexisting.open("a") as f:
                        f.write("\n")
                    report = reports / "crash-a-bin-2026-12-09.ips"
                    payload = {"procName": "crash-a-bin", "procPath": "/tmp/harness/crash-a/build/crash-a-bin"}
                    report.write_text('{"bug_type":"309"}\n' + json.dumps(payload))
                    os.utime(report, (batch_started, batch_started))
                    return 134
                return 1

            real_lstat = Path.lstat

            def lstat_without_birthtime(path):
                st = real_lstat(path)
                if path.suffix == ".ips":
                    return SimpleNamespace(st_mode=st.st_mode, st_mtime=st.st_mtime)
                return st

            out = io.StringIO()
            with patch.dict(planner.os.environ, HOME=tmp, GITHUB_STEP_SUMMARY=""), \
                    patch.object(planner, "HARNESSES", entries), \
                    patch.object(planner, "check_preference_lock_coverage"), \
                    patch.object(planner, "harness_locks", return_value=nullcontext()), \
                    patch.object(planner, "run_harness", side_effect=fake_run), \
                    patch.object(planner.time, "time", side_effect=lambda: next(clock_ticks, worker_started)), \
                    patch.object(Path, "lstat", lstat_without_birthtime), \
                    patch.object(planner, "CRASH_REPORT_WAIT_SECONDS", 0.1), \
                    patch.object(planner, "CRASH_REPORT_QUIET_SECONDS", 0.02), \
                    patch.object(planner, "CRASH_REPORT_POLL_SECONDS", 0.01), \
                    redirect_stdout(out):
                rc = planner.cmd_run(SimpleNamespace(names=["CrashA,FailB"], shard="unit", jobs=2))

        self.assertEqual(rc, 1)
        text = out.getvalue()
        crasha_block = text.split("=== CrashA: ", 1)[1].split("=== CrashA: FAIL", 1)[0]
        self.assertIn("Process: crash-a-bin", crasha_block)
        self.assertNotIn("BeforeRun", text)
        self.assertNotIn("=== Unattributed crash reports:", text)


class GlobalSelection(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.entries = [{"name": n, "dir": n, "run": n} for n in ("A", "B", "C")]
        self.index = [dict(h, always=False, deps=set(), weight=1) for h in self.entries]
        for key, value in (("REPO", root), ("HARNESSES", self.entries)):
            override = patch.object(planner, key, value)
            override.start()
            self.addCleanup(override.stop)
        for path in (planner.PLANNER_PATH, "harness/B/input", ".github/workflows/release.yml",
                     ".github/workflows/harness.yml", ".github/actions/test/action.yml"):
            (root / path).parent.mkdir(parents=True, exist_ok=True)
            (root / path).touch()
        self.source = root / planner.PLANNER_PATH
        self.source.write_bytes(self.registry(self.entries))

    def registry(self, entries):
        return ("HARNESSES = %r\n" % entries).encode()

    def selection(self, *paths):
        selected, _, reasons = planner.plan(self.index, list(paths), False)
        return [entry["name"] for entry in selected], " ".join(reasons)

    def with_base(self, old, *paths):
        with patch.object(planner, "read_base_planner", return_value=old):
            return self.selection(planner.PLANNER_PATH, *paths)

    def test_new_entry_and_path_selection(self):
        names, reason = self.with_base(self.registry(self.entries[1:]), "harness/B/input")
        self.assertEqual(names, ["A", "B"])
        self.assertIn("selects: A", reason)

    def test_entry_edits(self):
        for field, value in (("run", "other"), ("weight", 4), ("theos", True)):
            with self.subTest(field=field):
                old = [dict(self.entries[0], **{field: value}), *self.entries[1:]]
                self.assertEqual(self.with_base(self.registry(old))[0], ["A"])

    def test_removal(self):
        old = self.registry([*self.entries, {"name": "removed"}])
        self.assertEqual(self.with_base(old)[0], [])

    def test_reordered_common_entries_run_all(self):
        names, reason = self.with_base(self.registry(self.entries[::-1]))
        self.assertEqual(names, ["A", "B", "C"])
        self.assertIn("relative order", reason)

    def test_runtime_entry_derived_from_literal_runs_all(self):
        # C exists in the running registry but is derived rather than literal.
        derive = b"HARNESSES.append(dict(HARNESSES[0], name='C', dir='C'))\n"
        self.source.write_bytes(self.registry(self.entries[:2]) + derive)
        planner.HARNESSES[2]["run"] = "A"
        old = [dict(self.entries[0], run="old"), self.entries[1]]
        names, reason = self.with_base(self.registry(old) + derive)
        self.assertEqual(names, ["A", "B", "C"])
        self.assertIn("runtime HARNESSES", reason)

    def test_unsafe_comparison_on_either_side(self):
        valid = self.source.read_bytes()
        for bad in (valid.rstrip() + b"  # outside\n", b"HARNESSES = [entry()]\n",
                    b"HARNESSES = [{'name':'A', 'extra':set()}]\n",
                    self.registry(self.entries * 2), b"HARNESSES = ["):
            for old, new in ((bad, valid), (valid, bad)):
                with self.subTest(old=old, new=new):
                    self.source.write_bytes(new)
                    names, reason = self.with_base(old)
                    self.assertEqual(names, ["A", "B", "C"])
                    self.assertIn("run all:", reason)

    def test_missing_invalid_or_unreadable_base(self):
        for base in ("", "HEAD~1", "0" * 40):
            with self.subTest(base=base), patch.dict(planner.os.environ, HARNESS_PLAN_BASE=base):
                names, reason = self.selection(planner.PLANNER_PATH)
                self.assertEqual(names, ["A", "B", "C"])
                self.assertIn("run all:", reason)

    def test_github_paths(self):
        unrelated = ".github/workflows/release.yml"
        self.assertEqual(self.selection(unrelated)[0], [])
        self.index[1]["deps"].add(unrelated)
        self.assertEqual(self.selection(unrelated)[0], ["B"])
        for path in (".github/workflows/harness.yml", ".github/actions/test/action.yml"):
            self.assertEqual(self.selection(path)[0], ["A", "B", "C"])


class PreferenceLockCoverage(unittest.TestCase):
    def test_repository_scripts_satisfy_preference_lock_audit(self):
        planner.check_preference_lock_coverage()


if __name__ == "__main__":
    unittest.main()
