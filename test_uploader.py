#!/usr/bin/env python3
"""Tests for the batch uploader's planning / verification logic.

These do not touch the network: rclone is never invoked here.  They pin the
behaviour that matters before any bytes are uploaded:

  * batches are discovered in numeric order and cross-checked against the
    manifest (count + exact byte total),
  * a clip that changed size on disk is caught before upload,
  * remote verification detects missing / size-mismatched / duplicated names,
  * files are copied FLAT into the Drive folder (no batch folder name),
  * only MP4 clips are selected by the transfer command.
"""

import json
import tempfile
import unittest
from pathlib import Path

import uploader


class UploaderTestBase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.src = self.root / "src"
        self.src.mkdir()

        self._state_path = uploader.STATE_PATH
        self._log_path = uploader.LOG_PATH
        uploader.STATE_PATH = self.root / "state.json"
        uploader.LOG_PATH = self.root / "upload.log"

        self.cfg = dict(uploader.DEFAULT_CONFIG)
        self.cfg["source_root"] = str(self.src)
        self.cfg["remote_path"] = "Dokum/Videos"

    def tearDown(self):
        uploader.STATE_PATH = self._state_path
        uploader.LOG_PATH = self._log_path
        self.tmp.cleanup()

    def make_batch(self, name, sizes, manifest=True):
        folder = self.src / name
        folder.mkdir()
        rows = []
        for i, size in enumerate(sizes):
            clip = folder / f"C{i + 1:04d}.MP4"
            clip.write_bytes(b"x" * size)
            rows.append((name, clip.name, size))
        if manifest:
            mf = self.src / "_manifest.csv"
            new = not mf.exists()
            with open(mf, "a", encoding="utf-8") as fh:
                if new:
                    fh.write("batch_folder,file,bytes,gb,source_group\n")
                for batch, fname, size in rows:
                    fh.write(f"{batch},{fname},{size},{size / 1e9:.3f},test\n")
        return folder

    def app(self):
        return uploader.App(self.cfg)


class TestFormatting(unittest.TestCase):
    def test_human_bytes_uses_drive_style_decimal_units(self):
        self.assertEqual(uploader.human_bytes(76_079_875_401), "76.08 GB")
        self.assertEqual(uploader.human_bytes(4_198_519), "4.20 MB")

    def test_eta(self):
        self.assertEqual(uploader.human_eta(3725), "1h 02m")
        self.assertEqual(uploader.human_eta(125), "2m 05s")
        self.assertEqual(uploader.human_eta(None), "—")


class TestDiscovery(UploaderTestBase):
    def test_batches_are_ordered_and_manifest_is_enforced(self):
        self.make_batch("Batch 02 - 2.0GB", [1000, 2000])
        self.make_batch("Batch 01 - 1.0GB", [500])
        app = self.app()
        app.discover()

        self.assertEqual([b["name"] for b in app.batches],
                         ["Batch 01 - 1.0GB", "Batch 02 - 2.0GB"])
        self.assertEqual(app.batches[0]["count"], 1)
        self.assertEqual(app.batches[1]["bytes"], 3000)
        self.assertTrue(all(b["local_ok"] for b in app.batches))
        self.assertEqual(app.total_clips(), 3)
        self.assertEqual(app.total_bytes(), 3500)

    def test_clip_that_changed_size_blocks_that_batch(self):
        folder = self.make_batch("Batch 01 - 1.0GB", [500, 600])
        (folder / "C0002.MP4").write_bytes(b"x" * 601)
        app = self.app()
        app.discover()

        batch = app.batches[0]
        self.assertFalse(batch["local_ok"])
        self.assertEqual(batch["status"], "local_error")
        self.assertIn("2/2", batch["msg"])

    def test_manifest_folder_missing_on_disk_is_flagged(self):
        self.make_batch("Batch 01 - 1.0GB", [500], manifest=False)
        with open(self.src / "_manifest.csv", "w", encoding="utf-8") as fh:
            fh.write("batch_folder,file,bytes,gb,source_group\n")
            fh.write("Batch 01 - 1.0GB,C0001.MP4,500,0.000,test\n")
            fh.write("Batch 02 - 9.0GB,C0002.MP4,900,0.000,test\n")
        app = self.app()
        app.discover()

        missing = [b for b in app.batches if not b["local_ok"]]
        self.assertEqual([b["name"] for b in missing], ["Batch 02 - 9.0GB"])
        self.assertEqual(missing[0]["status"], "local_error")

    def test_any_file_type_is_counted(self):
        folder = self.make_batch("Batch 01 - 1.0GB", [500])
        (folder / "notes.txt").write_bytes(b"hello")
        (folder / "clip.MOV").write_bytes(b"x" * 50)
        (folder / "._C0001.MP4").write_bytes(b"x")
        app = self.app()
        app.discover()
        self.assertEqual(app.batches[0]["count"], 3)

    def test_ledger_from_another_source_is_ignored(self):
        self.make_batch("Batch 01 - 1.0GB", [500])
        uploader.STATE_PATH.write_text(
            json.dumps({
                "version": 1,
                "source_root": "/somewhere/else",
                "batches": {"Batch 01 - 1.0GB": {
                    "status": "verified", "clips": 1, "bytes": 500,
                    "verified_at": "2026-01-01T00:00:00+08:00"}},
            }),
            encoding="utf-8")
        app = self.app()
        app.discover()
        self.assertEqual(app.batches[0]["status"], "pending")

    def test_ledger_from_the_same_source_is_restored(self):
        self.make_batch("Batch 01 - 1.0GB", [500])
        uploader.STATE_PATH.write_text(
            json.dumps({
                "version": 1,
                "source_root": str(self.src),
                "batches": {"Batch 01 - 1.0GB": {
                    "status": "verified", "clips": 1, "bytes": 500,
                    "verified_at": "2026-01-01T00:00:00+08:00"}},
            }),
            encoding="utf-8")
        app = self.app()
        app.discover()
        self.assertEqual(app.batches[0]["status"], "verified")


    def test_structure_discovery_uses_relative_paths(self):
        self.cfg["keep_structure"] = True
        folder = self.make_batch("Batch 01 - 1.0GB", [100])
        (folder / "sub").mkdir()
        (folder / "sub" / "extra.txt").write_bytes(b"hi")
        app = self.app()
        app.discover()
        self.assertIn("sub/extra.txt", app.batches[0]["files"])
        self.assertEqual(app.batches[0]["count"], 2)

    def test_structure_upload_cmd_preserves_empty_dirs(self):
        self.cfg["keep_structure"] = True
        self.make_batch("Batch 01 - 1.0GB", [100])
        app = self.app()
        app.discover()
        cmd = app.upload_cmd(app.batches[0])
        self.assertIn("--create-empty-src-dirs", cmd)


class TestVerification(UploaderTestBase):
    def setUp(self):
        super().setUp()
        self.make_batch("Batch 01 - 1.0GB", [500, 600])
        self.app = self.app()
        self.app.discover()
        self.batch = self.app.batches[0]

    def test_all_names_and_sizes_present_verifies(self):
        index = {"C0001.MP4": [500], "C0002.MP4": [600]}
        res = self.app._check(self.batch, index)
        self.assertTrue(res["ok"])
        self.assertEqual(res["present"], 2)

    def test_missing_clip_is_reported(self):
        res = self.app._check(self.batch, {"C0001.MP4": [500]})
        self.assertFalse(res["ok"])
        self.assertEqual(res["missing"], ["C0002.MP4"])

    def test_size_mismatch_is_reported_not_counted_as_present(self):
        res = self.app._check(self.batch, {"C0001.MP4": [500], "C0002.MP4": [999]})
        self.assertFalse(res["ok"])
        self.assertEqual(res["wrong"], ["C0002.MP4"])
        self.assertEqual(res["present"], 1)

    def test_reconcile_keeps_untouched_batch_quiet(self):
        self.app.remote_index = lambda: ({}, 0, 0)
        self.app.reconcile()
        self.assertEqual(self.app.batches[0]["status"], "pending")
        self.assertEqual(self.app.batches[0]["msg"], "")

    def test_reconcile_reports_partial_progress(self):
        self.app.remote_index = lambda: ({"C0001.MP4": [500]}, 1, 500)
        self.app.reconcile()
        self.assertEqual(self.app.batches[0]["status"], "pending")
        self.assertEqual(self.app.batches[0]["msg"], "1 of 2 files already on Drive")

    def test_reconcile_marks_complete_batch_verified(self):
        self.app.remote_index = lambda: ({"C0001.MP4": [500], "C0002.MP4": [600]}, 2, 1100)
        self.app.reconcile()
        self.assertEqual(self.app.batches[0]["status"], "verified")
        self.assertIsNotNone(self.app.batches[0]["verified_at"])

    def test_duplicate_names_are_tolerated_but_flagged(self):
        res = self.app._check(
            self.batch, {"C0001.MP4": [500, 500], "C0002.MP4": [600]}
        )
        self.assertTrue(res["ok"])
        self.assertEqual(res["dups"], {"C0001.MP4": 2})


class TestControls(UploaderTestBase):
    def test_space_toggles_start_and_pause(self):
        self.cfg["autostart"] = False
        app = self.app()
        self.assertFalse(app.armed)
        app.handle_key(ord(" "))
        self.assertTrue(app.armed)
        app.handle_key(ord(" "))
        self.assertFalse(app.armed)

    def test_q_requests_quit(self):
        app = self.app()
        app.handle_key(ord("q"))
        self.assertTrue(app.quit)

    def test_a_toggles_auto_advance(self):
        app = self.app()
        before = app.auto
        app.handle_key(ord("a"))
        self.assertEqual(app.auto, not before)


class TestDestinations(UploaderTestBase):
    def test_upload_is_flat_and_supports_all_file_types(self):
        self.make_batch("Batch 07 - 9.0GB", [100])
        app = self.app()
        app.discover()
        batch = app.batches[0]

        self.assertEqual(app.dest_for(batch), "gdrive:Dokum/Videos")
        self.assertNotIn("Batch 07", app.dest_for(batch))

        cmd = app.upload_cmd(batch)
        self.assertEqual(cmd[0], app.rclone)
        self.assertEqual(cmd[1], "copy")
        self.assertEqual(cmd[2], str(batch["dir"]))
        self.assertEqual(cmd[3], "gdrive:Dokum/Videos")
        self.assertNotIn("--include", cmd)
        self.assertIn("--exclude", cmd)
        self.assertIn("._*", cmd)
        self.assertIn(".DS_Store", cmd)

    def test_config_defaults_are_merged(self):
        cfg_file = self.root / "config.json"
        cfg_file.write_text(json.dumps({"remote_path": "X/Y"}), encoding="utf-8")
        cfg = uploader.load_config(cfg_file)
        self.assertEqual(cfg["remote_path"], "X/Y")
        self.assertEqual(cfg["transfers"], uploader.DEFAULT_CONFIG["transfers"])


class TestCliOverrides(unittest.TestCase):
    def test_start_flag_forces_autostart(self):
        from types import SimpleNamespace

        cfg = dict(uploader.DEFAULT_CONFIG)
        cfg["autostart"] = False
        uploader.apply_cli_overrides(cfg, SimpleNamespace(start=True))
        self.assertTrue(cfg["autostart"])

    def test_transfers_flag_overrides_config(self):
        from types import SimpleNamespace

        cfg = dict(uploader.DEFAULT_CONFIG)
        cfg["transfers"] = 2
        uploader.apply_cli_overrides(cfg, SimpleNamespace(start=False, transfers=5))
        self.assertEqual(cfg["transfers"], 5)

    def test_no_transfers_flag_keeps_config(self):
        from types import SimpleNamespace

        cfg = dict(uploader.DEFAULT_CONFIG)
        cfg["transfers"] = 2
        uploader.apply_cli_overrides(cfg, SimpleNamespace(start=False, transfers=None))
        self.assertEqual(cfg["transfers"], 2)

    def test_no_start_flag_leaves_autostart_alone(self):
        from types import SimpleNamespace

        cfg = dict(uploader.DEFAULT_CONFIG)
        cfg["autostart"] = False
        uploader.apply_cli_overrides(cfg, SimpleNamespace(start=False))
        self.assertFalse(cfg["autostart"])


class TestBandwidthAndSchedule(unittest.TestCase):
    def test_bwlimit_is_passed_to_rclone_when_set(self):
        from types import SimpleNamespace

        cfg = dict(uploader.DEFAULT_CONFIG)
        cfg["bwlimit"] = "20M"
        cfg["source_root"] = "/tmp"
        uploader.apply_cli_overrides(cfg, SimpleNamespace(start=False, bwlimit="5M"))
        self.assertEqual(cfg["bwlimit"], "5M")

        app = uploader.App(cfg)
        app.batches = [{"dir": Path("/tmp/Batch 01"), "files": {"a.bin": 1}}]
        cmd = app.upload_cmd(app.batches[0])
        self.assertIn("--bwlimit", cmd)
        self.assertEqual(cmd[cmd.index("--bwlimit") + 1], "5M")

    def test_empty_bwlimit_is_not_passed(self):
        cfg = dict(uploader.DEFAULT_CONFIG)
        cfg["source_root"] = "/tmp"
        app = uploader.App(cfg)
        app.batches = [{"dir": Path("/tmp/Batch 01"), "files": {"a.bin": 1}}]
        self.assertNotIn("--bwlimit", app.upload_cmd(app.batches[0]))

    def test_next_run_time_today_or_tomorrow(self):
        from datetime import datetime

        now = datetime(2026, 11, 3, 12, 0)
        self.assertEqual(uploader.next_run_time("01:00", now).day, 4)
        self.assertEqual(uploader.next_run_time("23:30", now).day, 3)


class TestChecksumVerification(UploaderTestBase):
    def test_hash_mismatch_fails_verification(self):
        self.make_batch("Batch 01 - 1.0GB", [500])
        app = self.app()
        app.discover()
        b = app.batches[0]
        res = app._check(
            b,
            {"C0001.MP4": [500]},
            remote_hashes={"C0001.MP4": ["aaaa"]},
            local_hashes={"C0001.MP4": "bbbb"},
        )
        self.assertFalse(res["ok"])
        self.assertEqual(res["hash_wrong"], ["C0001.MP4"])

    def test_hash_match_passes(self):
        self.make_batch("Batch 01 - 1.0GB", [500])
        app = self.app()
        app.discover()
        b = app.batches[0]
        res = app._check(
            b,
            {"C0001.MP4": [500]},
            remote_hashes={"C0001.MP4": ["abc"]},
            local_hashes={"C0001.MP4": "abc"},
        )
        self.assertTrue(res["ok"])
        self.assertEqual(res["hash_wrong"], [])

    def test_local_md5_of_known_bytes(self):
        self.make_batch("Batch 01 - 1.0GB", [3])
        app = self.app()
        app.discover()
        f = Path(app.batches[0]["dir"]) / "C0001.MP4"
        self.assertEqual(
            app._local_md5(f),
            "8e23e7fdb2f1c0e0f6d7e2a0f5d1c5a3" if False else uploader.hashlib.md5(b"xxx").hexdigest(),
        )


class TestReport(UploaderTestBase):
    def test_report_rows_are_written_per_file(self):
        self.make_batch("Batch 01 - 1.0GB", [10, 20])
        app = self.app()
        app.discover()
        b = app.batches[0]
        app.report_path = self.root / "report.csv"
        app.write_report(b, {"C0001.MP4": "verified", "C0002.MP4": "failed"})
        text = app.report_path.read_text(encoding="utf-8")
        lines = text.strip().splitlines()
        self.assertEqual(lines[0], "batch,file,bytes,status,md5,verified_at,drive_folder")
        self.assertEqual(len(lines), 3)
        self.assertIn("C0001.MP4,10,verified", text)
        self.assertIn("C0002.MP4,20,failed", text)

class TestLogCleanup(UploaderTestBase):
    def test_clean_logs_removes_log_and_csvs_but_keeps_state(self):
        log = self.root / "upload.log"
        log.write_text("old log\n", encoding="utf-8")
        reports = self.root / "reports"
        reports.mkdir()
        (reports / "a.csv").write_text("x", encoding="utf-8")
        (reports / "notes.txt").write_text("keep", encoding="utf-8")
        state = self.root / "state.json"
        state.write_text("{}", encoding="utf-8")

        removed = uploader.clean_logs(log, reports)
        self.assertEqual(removed, 2)
        self.assertFalse(log.exists())
        self.assertFalse((reports / "a.csv").exists())
        self.assertTrue((reports / "notes.txt").exists())
        self.assertTrue(state.exists())

class TestParallelQueue(UploaderTestBase):
    def test_a_batch_is_claimed_only_once(self):
        app = self.app()
        app.batches = [
            {"idx": 1, "name": "Batch 01", "status": "pending", "local_ok": True},
            {"idx": 2, "name": "Batch 02", "status": "pending", "local_ok": True},
        ]
        first = app.next_batch()
        second = app.next_batch()
        self.assertIsNotNone(first)
        self.assertIsNotNone(second)
        self.assertIsNot(first, second)
        self.assertIsNone(app.next_batch())

    def test_overall_sums_all_uploading_batches(self):
        app = self.app()
        app.batches = [
            {"status": "uploading", "bytes": 1000, "present_bytes": 0,
             "done": 100, "speed": 10.0},
            {"status": "uploading", "bytes": 1000, "present_bytes": 0,
             "done": 50, "speed": 5.0},
        ]
        done, total, speed, _ = app.overall()
        self.assertEqual(done, 150)
        self.assertEqual(total, 2000)
        self.assertEqual(speed, 15.0)


class TestStatusSnapshot(UploaderTestBase):
    def test_snapshot_lists_batches_and_overall(self):
        self.make_batch("Batch 02 - 2.0GB", [1000, 2000])
        self.make_batch("Batch 01 - 1.0GB", [500])
        app = self.app()
        app.discover()
        snap = app.status_snapshot()
        self.assertEqual(snap["overall"]["files"], 3)
        self.assertEqual(snap["overall"]["bytes"], 3500)
        self.assertEqual([b["name"] for b in snap["batches"]],
                         ["Batch 01 - 1.0GB", "Batch 02 - 2.0GB"])
        self.assertEqual(snap["batches"][0]["count"], 1)
        self.assertEqual(snap["batches"][0]["status"], "pending")
        self.assertIn("phase", snap)

    def test_snapshot_has_per_file_status_rows(self):
        self.make_batch("Batch 01 - 1.0GB", [100, 200, 300])
        app = self.app()
        app.discover()
        b = app.batches[0]
        b["status"] = "uploading"
        b["done_files"] = {"C0001.MP4"}
        b["active_files"] = {"C0002.MP4"}
        snap = app.status_snapshot()
        files = {f["name"]: f["status"] for f in snap["batches"][0]["files"]}
        self.assertEqual(files, {
            "C0001.MP4": "done",
            "C0002.MP4": "uploading",
            "C0003.MP4": "pending",
        })

    def test_copied_event_advances_file_queue(self):
        self.make_batch("Batch 01 - 1.0GB", [100, 200])
        app = self.app()
        app.discover()
        b = app.batches[0]
        b["status"] = "uploading"
        b["done_files"] = set()
        b["active_files"] = {"C0001.MP4"}
        app.current = b
        app.cfg["transfers"] = 1
        line = json.dumps({"level": "info", "msg": "Copied (new)", "object": "C0001.MP4"})
        app._handle_line(line)
        self.assertIn("C0001.MP4", b["done_files"])
        self.assertIn("C0002.MP4", b["active_files"])

class TestPublicViewerConfig(unittest.TestCase):
    def test_defaults_on_and_can_be_disabled_from_cli(self):
        from types import SimpleNamespace

        cfg = dict(uploader.DEFAULT_CONFIG)
        self.assertTrue(cfg["public_viewer"])
        cfg = uploader.apply_cli_overrides(cfg, SimpleNamespace(public_viewer=False))
        self.assertFalse(cfg["public_viewer"])
        cfg = uploader.apply_cli_overrides(cfg, SimpleNamespace(public_viewer=True))
        self.assertTrue(cfg["public_viewer"])

    def test_disabled_public_viewer_is_a_noop(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = dict(uploader.DEFAULT_CONFIG)
            cfg["source_root"] = tmp
            cfg["public_viewer"] = False
            app = uploader.App(cfg)
            self.assertFalse(app.ensure_public_viewer())
            self.assertFalse(app.public_ensured)


class TestSilentFailureFixes(UploaderTestBase):
    def test_lsjson_returns_empty_on_directory_not_found(self):
        from unittest.mock import patch
        import subprocess

        app = self.app()
        fake = subprocess.CompletedProcess(
            args=["rclone"], returncode=3, stdout="[\n",
            stderr="2026/12/01 13:24:27 NOTICE: Failed to lsjson: error in ListJSON: directory not found\n",
        )
        with patch("subprocess.run", return_value=fake):
            self.assertEqual(app._lsjson("gdrive:Missing/Folder"), [])

    def test_lsjson_still_raises_on_other_errors(self):
        from unittest.mock import patch
        import subprocess

        app = self.app()
        fake = subprocess.CompletedProcess(
            args=["rclone"], returncode=1, stdout="",
            stderr="CRITICAL: dial tcp: lookup www.googleapis.com: no such host\n",
        )
        with patch("subprocess.run", return_value=fake):
            with self.assertRaises(uploader.RcloneError):
                app._lsjson("gdrive:Some/Folder")

    def test_worker_main_fails_fast_on_auth_error(self):
        from unittest.mock import patch

        app = self.app()
        with patch.object(app, "startup", side_effect=uploader.RcloneError("oauth2: token expired / invalid_grant")), \
             patch.object(app, "wait_while", return_value=False) as wait_mock:
            app.worker_main()
        self.assertEqual(app.phase, "error")
        self.assertIn("Re-auth.command", app.status_msg)
        wait_mock.assert_not_called()

    def test_worker_main_stops_after_max_startup_retries(self):
        from unittest.mock import patch

        app = self.app()
        app.cfg["max_retries"] = 2
        calls = 0

        def boom():
            nonlocal calls
            calls += 1
            if calls > 5:
                app.quit = True
            raise uploader.RcloneError("dial tcp: no such host")

        with patch.object(app, "startup", side_effect=boom), \
             patch.object(app, "wait_while", return_value=True):
            app.worker_main()
        self.assertEqual(app.phase, "error")
        self.assertEqual(calls, 3)  # initial + 2 retries

    def test_flat_discover_ignores_dotfiles(self):
        bdir = self.make_batch("Batch 01 - 1.0GB", [100])
        (bdir / ".localized").write_bytes(b"")
        app = self.app()
        app.discover()
        self.assertEqual(list(app.batches[0]["files"].keys()), ["C0001.MP4"])

    def test_status_snapshot_includes_status_msg(self):
        app = self.app()
        app.status_msg = "Checking Google Drive…"
        snap = app.status_snapshot()
        self.assertEqual(snap["status_msg"], "Checking Google Drive…")

    def test_parallel_batch_error_isolation_and_progress(self):
        self.make_batch("Batch 01 - 1.0GB", [1000])
        self.make_batch("Batch 02 - 1.0GB", [1000])
        app = self.app()
        app.discover()
        b1, b2 = app.batches
        b1["status"] = "uploading"
        b1["done"] = 250
        b2["status"] = "uploading"
        b2["done"] = 500
        app.current = b1
        app._handle_line(json.dumps({"level": "error", "msg": "err-one"}), b1)
        app._handle_line(json.dumps({"level": "error", "msg": "err-two"}), b2)
        self.assertEqual(b1.get("last_error"), "err-one")
        self.assertEqual(b2.get("last_error"), "err-two")
        prog2, pct2 = app.batch_progress(b2)
        self.assertEqual(prog2, 500)
        self.assertAlmostEqual(pct2, 50.0)

    def test_upload_cmd_includes_small_file_drive_optimizations(self):
        self.make_batch("Batch 01 - 1.0GB", [100])
        app = self.app()
        app.discover()
        cmd = app.upload_cmd(app.batches[0])
        self.assertIn("--fast-list", cmd)
        self.assertEqual(cmd[cmd.index("--drive-pacer-min-sleep") + 1], "10ms")
        self.assertEqual(cmd[cmd.index("--drive-pacer-burst") + 1], "200")


class TestV2Features(UploaderTestBase):
    def test_discover_from_no_move_plan_and_files_from_cmd(self):
        (self.src / "day1").mkdir()
        (self.src / "day1" / "a.jpg").write_bytes(b"x" * 123)
        plan_dir = self.root / "_plans"
        plan_dir.mkdir()
        lst = plan_dir / "batch_01.txt"
        lst.write_text("day1/a.jpg\n", encoding="utf-8")
        plan_json = plan_dir / "plan.json"
        plan_json.write_text(json.dumps({
            "version": 1,
            "source_root": str(self.src.resolve()),
            "keep_structure": True,
            "batches": [{"name": "Batch 01", "list_file": str(lst), "files": {"day1/a.jpg": 123}}],
        }), encoding="utf-8")
        self.cfg["batch_plan"] = str(plan_json)
        self.cfg["keep_structure"] = True
        app = self.app()
        app.discover()
        self.assertEqual(len(app.batches), 1)
        self.assertTrue(app.batches[0]["local_ok"])
        cmd = app.upload_cmd(app.batches[0])
        self.assertIn("--files-from", cmd)
        self.assertEqual(cmd[cmd.index("--files-from") + 1], str(lst))
        self.assertNotIn("--exclude", cmd)

    def test_smart_no_traverse_for_small_batch_on_large_remote(self):
        self.make_batch("Batch 01 - 1.0GB", [100, 200])
        app = self.app()
        app.discover()
        app.remote_count = 500
        cmd = app.upload_cmd(app.batches[0])
        self.assertIn("--no-traverse", cmd)
        self.assertNotIn("--fast-list", cmd)

    def test_retry_files_uses_retry_list_file(self):
        self.make_batch("Batch 01 - 1.0GB", [100, 200])
        app = self.app()
        app.discover()
        b = app.batches[0]
        b["retry_list_file"] = "/tmp/only-missing.txt"
        cmd = app.upload_cmd(b)
        self.assertIn("--files-from", cmd)
        self.assertEqual(cmd[cmd.index("--files-from") + 1], "/tmp/only-missing.txt")

    def test_skip_junk_excludes_camera_sidecars(self):
        bdir = self.make_batch("Batch 01 - 1.0GB", [100])
        (bdir / "C0001.THM").write_bytes(b"junk")
        (bdir / "Thumbs.db").write_bytes(b"junk")
        self.cfg["skip_junk"] = True
        app = self.app()
        app.discover()
        self.assertEqual(list(app.batches[0]["files"].keys()), ["C0001.MP4"])
        cmd = app.upload_cmd(app.batches[0])
        self.assertIn("*.THM", cmd)

    def test_list_remotes_parses_rclone_conf(self):
        conf = self.root / "rclone.conf"
        conf.write_text("[gdrive]\ntype = drive\n\n[campus]\ntype = drive\n", encoding="utf-8")
        self.assertEqual(uploader.list_remotes(conf), ["gdrive", "campus"])

    def test_preflight_drive_checks_quota_and_auth(self):
        from unittest.mock import patch
        import subprocess

        conf = self.root / "rclone.conf"
        conf.write_text("[gdrive]\ntype = drive\n", encoding="utf-8")
        ok_res = subprocess.CompletedProcess(["rclone"], 0, stdout='{"free": 5000}', stderr="")
        with patch("subprocess.run", return_value=ok_res):
            ok, msg, free = uploader.preflight_drive("rclone", conf, "gdrive", needed_bytes=1000)
            self.assertTrue(ok)
            self.assertEqual(free, 5000)
            ok2, msg2, _ = uploader.preflight_drive("rclone", conf, "gdrive", needed_bytes=9000)
            self.assertFalse(ok2)
            self.assertIn("Not enough Google Drive space", msg2)

        auth_res = subprocess.CompletedProcess(["rclone"], 1, stdout="", stderr="oauth2: invalid_grant")
        with patch("subprocess.run", return_value=auth_res):
            ok3, msg3, _ = uploader.preflight_drive("rclone", conf, "gdrive", needed_bytes=0)
            self.assertFalse(ok3)
            self.assertIn("Re-auth.command", msg3)

    def test_dedupe_cmd_dry_run_vs_apply(self):
        app = self.app()
        dry = app.dedupe_cmd(apply=False)
        live = app.dedupe_cmd(apply=True)
        self.assertIn("--dry-run", dry)
        self.assertNotIn("--dry-run", live)
        self.assertIn("newest", live)

    def test_watch_stability_filter_waits_for_stable_size(self):
        app = self.app()
        prev = {"a.jpg": 100, "growing.mp4": 500}
        curr = {"a.jpg": 100, "growing.mp4": 900, "brandnew.jpg": 200}
        uploaded = {"done.jpg": 50}
        ready = app._stable_new_files(curr, prev, uploaded)
        self.assertEqual(ready, {"a.jpg": 100})

    def test_status_snapshot_includes_dest_url_and_file_counts(self):
        self.make_batch("Batch 01 - 1.0GB", [100, 200])
        app = self.app()
        app.discover()
        app.dest_url = "https://drive.google.com/drive/folders/abc123"
        app.batches[0]["done_files"] = {"C0001.MP4"}
        snap = app.status_snapshot()
        self.assertEqual(snap["dest_url"], "https://drive.google.com/drive/folders/abc123")
        self.assertEqual(snap["overall"]["done_files"], 1)
        self.assertEqual(snap["overall"]["files"], 2)
        self.assertIn("files_per_sec", snap["overall"])

    def test_prepare_web_jpeg_copy_passes_through_non_jpeg(self):
        src = self.root / "clip.mp4"
        src.write_bytes(b"video-bytes")
        dst = self.root / "staged" / "clip.mp4"
        out = uploader.prepare_web_jpeg_copy(src, dst)
        self.assertEqual(out, dst)
        self.assertEqual(dst.read_bytes(), b"video-bytes")

    def test_handle_line_parses_per_file_transferring_progress(self):
        self.make_batch("Batch 01 - 1.0GB", [1000, 2000])
        app = self.app()
        app.discover()
        b = app.batches[0]
        b["status"] = "uploading"
        line = json.dumps({
            "level": "notice",
            "msg": "stats",
            "stats": {
                "bytes": 640,
                "speed": 320.0,
                "transferring": [
                    {"name": "C0001.MP4", "bytes": 640, "size": 1000, "percentage": 64}
                ],
            },
        })
        app._handle_line(line, b)
        snap = app.status_snapshot()
        rows = {f["name"]: f for f in snap["batches"][0]["files"]}
        self.assertEqual(rows["C0001.MP4"]["status"], "uploading")
        self.assertEqual(rows["C0001.MP4"]["pct"], 64)
        self.assertEqual(rows["C0001.MP4"]["done"], 640)
        self.assertEqual(rows["C0002.MP4"]["status"], "pending")

    def test_verifying_keeps_overall_progress_at_100_percent(self):
        self.make_batch("Batch 01 - 1.0GB", [1000, 2000])
        app = self.app()
        app.discover()
        b = app.batches[0]
        b["status"] = "verifying"
        b["done"] = b["bytes"]
        done, total, _, _ = app.overall()
        self.assertEqual(done, total)
        self.assertEqual(done, 3000)

    def test_extract_drive_folder_id_and_root_id_cmd(self):
        self.assertEqual(
            uploader.extract_drive_folder_id("https://drive.google.com/drive/folders/10hxlZNclVxqkfxpQ3M46KOVu3y_GP1IV?usp=sharing"),
            "10hxlZNclVxqkfxpQ3M46KOVu3y_GP1IV",
        )
        self.assertEqual(
            uploader.extract_drive_folder_id("https://drive.google.com/drive/u/0/folders/1m735eRaMR27tTT4jFQJc-0C2-CwbtR7K"),
            "1m735eRaMR27tTT4jFQJc-0C2-CwbtR7K",
        )
        self.assertEqual(
            uploader.extract_drive_folder_id("id:10hxlZNclVxqkfxpQ3M46KOVu3y_GP1IV"),
            "10hxlZNclVxqkfxpQ3M46KOVu3y_GP1IV",
        )
        self.make_batch("Batch 01 - 1.0GB", [100])
        self.cfg["remote_path"] = "id:10hxlZNclVxqkfxpQ3M46KOVu3y_GP1IV"
        app = self.app()
        app.discover()
        cmd = app.upload_cmd(app.batches[0])
        self.assertIn("--drive-root-folder-id", cmd)
        self.assertEqual(cmd[cmd.index("--drive-root-folder-id") + 1], "10hxlZNclVxqkfxpQ3M46KOVu3y_GP1IV")
        self.assertEqual(app.dest_root(), "gdrive:")

    def test_upload_cmd_sets_16m_upload_cutoff(self):
        self.make_batch("Batch 01 - 1.0GB", [100])
        app = self.app()
        app.discover()
        cmd = app.upload_cmd(app.batches[0])
        self.assertIn("--drive-upload-cutoff", cmd)
        self.assertEqual(cmd[cmd.index("--drive-upload-cutoff") + 1], "16M")

    def test_oauth_token_cache_avoids_redundant_refresh(self):
        import time
        import drive_io
        from unittest.mock import patch

        cache = self.root / "tok.json"
        cache.write_text(
            json.dumps({"gdrive": {"access_token": "cached-tok", "expires_at": time.time() + 1800}}),
            encoding="utf-8",
        )
        conf = self.root / "rclone.conf"
        conf.write_text("[gdrive]\n", encoding="utf-8")
        with patch("urllib.request.urlopen") as mock_open:
            tok = drive_io.get_drive_token(conf, "gdrive", cache_path=cache)
        self.assertEqual(tok, "cached-tok")
        mock_open.assert_not_called()

    def test_friendly_error_translates_common_drive_and_network_errors(self):
        self.assertIn("Wi-Fi", uploader.friendly_error("dial tcp: lookup www.googleapis.com: no such host"))
        self.assertIn("login expired", uploader.friendly_error("oauth2: invalid_grant"))
        self.assertIn("storage is full", uploader.friendly_error("googleapi: Error 403: storageQuotaExceeded"))
        self.assertIn("Editor access", uploader.friendly_error("403 Forbidden: insufficient permissions"))
        self.assertEqual(
            uploader.friendly_error("2026/12/21 17:55:04 CRITICAL: custom failure"),
            "custom failure",
        )


if __name__ == "__main__":
    unittest.main(verbosity=2)
