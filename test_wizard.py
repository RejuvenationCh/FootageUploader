#!/usr/bin/env python3
"""Tests for the New Upload wizard.

Pure planning / file-layout logic only: nothing here touches the network,
rclone, the real config.json or the real wizard_state.json.
"""

import csv
import json
import tempfile
import unittest
from pathlib import Path

import wizard


def make_clip(path: Path, size: int):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"x" * size)
    return path


class WizardTestBase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def clip(self, rel, size):
        return make_clip(self.root / rel, size)


class TestScan(WizardTestBase):
    def test_finds_all_files_recursively_and_groups_by_top_folder(self):
        self.clip("a/one.MP4", 10)
        self.clip("a/two.mp4", 20)
        self.clip("b/three.MOV", 30)
        self.clip("four.MP4", 40)
        self.clip("a/notes.txt", 5)
        self.clip("a/._one.MP4", 10)
        self.clip("a/.DS_Store", 2)
        (self.root / "_manifest.csv").write_text("x", encoding="utf-8")
        (self.root / "_README_upload.md").write_text("x", encoding="utf-8")
        (self.root / "_undo_batches.sh").write_text("x", encoding="utf-8")

        clips = wizard.scan_files(self.root)
        names = sorted(c["name"] for c in clips)
        self.assertEqual(names, ["four.MP4", "notes.txt", "one.MP4", "three.MOV", "two.mp4"])
        self.assertEqual(len(clips), 5)

        groups = {c["name"]: c["group"] for c in clips}
        self.assertEqual(groups["one.MP4"], "a")
        self.assertEqual(groups["four.MP4"], "")
        self.assertEqual(groups["notes.txt"], "a")

    def test_sizes_and_relative_paths_are_exact(self):
        self.clip("a/one.MP4", 1234)
        clip = wizard.scan_files(self.root)[0]
        self.assertEqual(clip["size"], 1234)
        self.assertEqual(clip["rel"], Path("a/one.MP4"))


class TestDuplicates(WizardTestBase):
    def test_duplicate_basenames_case_insensitive(self):
        clips = [
            {"path": self.root / "a" / "C0001.MP4", "rel": Path("a/C0001.MP4"),
             "name": "C0001.MP4", "size": 1, "group": "a"},
            {"path": self.root / "b" / "c0001.mp4", "rel": Path("b/c0001.mp4"),
             "name": "c0001.mp4", "size": 1, "group": "b"},
        ]
        dups = wizard.find_duplicate_names(clips)
        self.assertIn("c0001.mp4", dups)
        self.assertEqual(len(dups["c0001.mp4"]), 2)


class TestPlan(WizardTestBase):
    def clips(self, n, size=1_000_000_000):
        return [
            {"path": self.root / f"C{i:04d}.MP4", "rel": Path(f"C{i:04d}.MP4"),
             "name": f"C{i:04d}.MP4", "size": size, "group": ""}
            for i in range(n)
        ]

    def test_every_clip_lands_in_exactly_one_batch(self):
        clips = self.clips(23)
        batches = wizard.plan_batches(clips, 9_000_000_000, 5_000_000_000, 10_000_000_000)
        seen = [f["name"] for b in batches for f in b["files"]]
        self.assertEqual(sorted(seen), sorted(c["name"] for c in clips))
        self.assertEqual(len(seen), len(set(seen)))

    def test_no_batch_exceeds_maximum(self):
        clips = self.clips(23)
        batches = wizard.plan_batches(clips, 9_000_000_000, 5_000_000_000, 10_000_000_000)
        for b in batches:
            self.assertLessEqual(b["bytes"], 10_000_000_000)
        self.assertEqual(sum(b["bytes"] for b in batches), 23_000_000_000)

    def test_small_tail_is_merged_into_previous_batch(self):
        clips = self.clips(10)  # 9 + 1 -> one 10 GB batch
        batches = wizard.plan_batches(clips, 9_000_000_000, 5_000_000_000, 10_000_000_000)
        self.assertEqual(len(batches), 1)
        self.assertEqual(batches[0]["bytes"], 10_000_000_000)

    def test_small_tail_too_big_to_merge_stays_alone(self):
        clips = self.clips(20)  # 9 + 9 + 2: 2 GB cannot merge into 9 GB (would be 11)
        batches = wizard.plan_batches(clips, 9_000_000_000, 5_000_000_000, 10_000_000_000)
        self.assertEqual([b["bytes"] for b in batches], [9_000_000_000, 9_000_000_000, 2_000_000_000])

    def test_single_oversized_clip_gets_its_own_batch(self):
        clips = [{"path": self.root / "huge.MP4", "rel": Path("huge.MP4"),
                  "name": "huge.MP4", "size": 11_000_000_000, "group": ""},
                 {"path": self.root / "small.MP4", "rel": Path("small.MP4"),
                  "name": "small.MP4", "size": 1_000_000_000, "group": ""}]
        batches = wizard.plan_batches(clips, 9_000_000_000, 5_000_000_000, 10_000_000_000)
        self.assertEqual(len(batches), 2)
        self.assertEqual(batches[0]["files"][0]["name"], "huge.MP4")

    def test_batch_names_are_numbered_and_sized(self):
        clips = self.clips(10)
        batches = wizard.plan_batches(clips, 9_000_000_000, 5_000_000_000, 10_000_000_000)
        self.assertEqual(batches[0]["name"], "Batch 01 - 10.0GB")

    def test_max_files_caps_each_batch(self):
        clips = self.clips(10, size=100_000_000)
        batches = wizard.plan_batches(clips, 9_000_000_000, 5_000_000_000,
                                      10_000_000_000, max_files=3)
        self.assertTrue(all(len(b["files"]) <= 3 for b in batches))
        seen = [f["name"] for b in batches for f in b["files"]]
        self.assertEqual(sorted(seen), sorted(c["name"] for c in clips))

    def test_groups_are_kept_contiguous(self):
        clips = [
            {"path": self.root / "b" / "b1.MP4", "rel": Path("b/b1.MP4"),
             "name": "b1.MP4", "size": 6_000_000_000, "group": "b"},
            {"path": self.root / "a" / "a1.MP4", "rel": Path("a/a1.MP4"),
             "name": "a1.MP4", "size": 6_000_000_000, "group": "a"},
        ]
        batches = wizard.plan_batches(clips, 9_000_000_000, 5_000_000_000, 10_000_000_000)
        self.assertEqual(batches[0]["files"][0]["name"], "a1.MP4")


class TestManifest(WizardTestBase):
    def test_manifest_has_one_row_per_clip(self):
        self.clip("a/one.MP4", 11)
        self.clip("a/two.MP4", 22)
        clips = wizard.scan_files(self.root)
        batches = wizard.plan_batches(clips, 9_000_000_000, 5_000_000_000, 10_000_000_000)
        path = wizard.write_manifest(self.root, batches)

        with open(path, newline="", encoding="utf-8") as fh:
            rows = list(csv.DictReader(fh))
        self.assertEqual(len(rows), 2)
        self.assertEqual({r["file"] for r in rows}, {"one.MP4", "two.MP4"})
        self.assertEqual(int(rows[0]["bytes"]), 11)
        self.assertEqual(rows[0]["batch_folder"], batches[0]["name"])


class TestUndo(WizardTestBase):
    def test_undo_script_restores_original_relative_path(self):
        self.clip("cardA/one.MP4", 10)
        clips = wizard.scan_files(self.root)
        batches = wizard.plan_batches(clips, 9_000_000_000, 5_000_000_000, 10_000_000_000)
        path = wizard.write_undo_script(self.root, batches)
        text = path.read_text(encoding="utf-8")

        self.assertIn("#!/bin/zsh", text)
        self.assertIn(str(batches[0]["name"]), text)
        self.assertIn("cardA/one.MP4", text)


class TestConfig(WizardTestBase):
    def test_update_preserves_other_keys(self):
        cfg_path = self.root / "config.json"
        cfg_path.write_text(json.dumps({"remote": "gdrive", "transfers": 2,
                                        "source_root": "/old", "remote_path": "old/path"}),
                            encoding="utf-8")
        wizard.update_config(cfg_path, "/new/source", "gdrive:new/path")
        cfg = json.loads(cfg_path.read_text(encoding="utf-8"))
        self.assertEqual(cfg["source_root"], "/new/source")
        self.assertEqual(cfg["remote_path"], "new/path")
        self.assertEqual(cfg["transfers"], 2)


class TestState(WizardTestBase):
    def test_history_is_appended_and_capped(self):
        path = self.root / "wizard_state.json"
        state = wizard.load_state(path)
        for i in range(12):
            state = wizard.remember_run(state, {"when": f"t{i}", "clips": i})
        wizard.save_state(state, path)
        state2 = wizard.load_state(path)
        self.assertEqual(len(state2["history"]), 10)
        self.assertEqual(state2["history"][-1]["clips"], 11)
        self.assertEqual(state2["last"]["clips"], 11)


class TestExistingLayout(WizardTestBase):
    def test_detects_existing_batch_folders(self):
        (self.root / "Batch 01 - 8.4GB").mkdir()
        (self.root / "Batch 02 - 8.4GB").mkdir()
        (self.root / "random").mkdir()
        found = wizard.has_existing_batches(self.root)
        self.assertEqual([p.name for p in found], ["Batch 01 - 8.4GB", "Batch 02 - 8.4GB"])


class TestMove(WizardTestBase):
    def test_moves_every_clip_once_and_leaves_no_original(self):
        self.clip("one.MP4", 10)
        self.clip("two.MP4", 10)
        clips = wizard.scan_files(self.root)
        batches = wizard.plan_batches(clips, 9_000_000_000, 5_000_000_000, 10_000_000_000)
        wizard.write_undo_script(self.root, batches)
        wizard.move_files(self.root, batches)

        moved = list((self.root / batches[0]["name"]).glob("*.MP4"))
        self.assertEqual(len(moved), 2)
        self.assertFalse((self.root / "one.MP4").exists())
        self.assertFalse((self.root / "two.MP4").exists())


class TestStructure(WizardTestBase):
    def test_manifest_has_a_path_column(self):
        self.clip("a/one.MP4", 10)
        clips = wizard.scan_files(self.root)
        batches = wizard.plan_batches(clips, 9_000_000_000, 5_000_000_000, 10_000_000_000)
        path = wizard.write_manifest(self.root, batches)
        header = path.read_text(encoding="utf-8").splitlines()[0]
        self.assertIn("path", header.split(","))

    def test_structure_move_keeps_relative_directories(self):
        self.clip("a/sub/one.MP4", 10)
        clips = wizard.scan_files(self.root)
        batches = wizard.plan_batches(clips, 9_000_000_000, 5_000_000_000, 10_000_000_000)
        wizard.write_undo_script(self.root, batches)
        wizard.move_files(self.root, batches, keep_structure=True)
        moved = self.root / batches[0]["name"] / "a" / "sub" / "one.MP4"
        self.assertTrue(moved.exists())
        self.assertFalse((self.root / "a" / "sub" / "one.MP4").exists())


class TestDrivePath(unittest.TestCase):
    def test_plain_path_gets_remote_prefix(self):
        self.assertEqual(wizard.normalize_drive_path("Dokum/Videos", "gdrive"),
                         "gdrive:Dokum/Videos")

    def test_full_spec_is_left_alone(self):
        self.assertEqual(wizard.normalize_drive_path("gdrive:UC/Videos", "gdrive"),
                         "gdrive:UC/Videos")

    def test_leading_slash_is_trimmed(self):
        self.assertEqual(wizard.normalize_drive_path("gdrive:/UC/Videos", "gdrive"),
                         "gdrive:UC/Videos")

    def test_trailing_space_in_drive_folder_is_preserved(self):
        self.assertEqual(wizard.normalize_drive_path("gdrive:UC/Campjur/Dokum \n", "gdrive"),
                         "gdrive:UC/Campjur/Dokum ")


class TestSilentFailureFixes(WizardTestBase):
    def test_undo_script_uses_relative_path_when_keep_structure(self):
        self.clip("a/sub/one.MP4", 10)
        clips = wizard.scan_files(self.root)
        batches = wizard.plan_batches(clips, 9_000_000_000, 5_000_000_000, 10_000_000_000)
        undo = wizard.write_undo_script(self.root, batches, keep_structure=True)
        text = undo.read_text(encoding="utf-8")
        self.assertIn(f"{batches[0]['name']}/a/sub/one.MP4", text)

    def test_dry_run_plan_json_written_for_existing_batches(self):
        self.clip("a/one.MP4", 100)
        clips = wizard.scan_files(self.root)
        batches = wizard.plan_batches(clips, 9_000_000_000, 5_000_000_000, 10_000_000_000)
        wizard.write_manifest(self.root, batches, keep_structure=True)
        wizard.move_files(self.root, batches, keep_structure=True)
        plan_out = self.root / "plan.json"
        rc = wizard.main([
            "--source", str(self.root),
            "--remote-path", "gdrive:UC/Test",
            "--batch-gb", "5",
            "--keep-structure",
            "--dry-run", "--yes",
            "--plan-json", str(plan_out),
        ])
        self.assertEqual(rc, 0)
        self.assertTrue(plan_out.exists())
        data = json.loads(plan_out.read_text(encoding="utf-8"))
        self.assertEqual(data["batch_count"], 1)
        self.assertEqual(data["total_files"], 1)
        self.assertEqual(data["total_bytes"], 100)

    def test_existing_batches_structure_mismatch_fails_loudly(self):
        self.clip("a/one.MP4", 100)
        clips = wizard.scan_files(self.root)
        batches = wizard.plan_batches(clips, 9_000_000_000, 5_000_000_000, 10_000_000_000)
        wizard.write_manifest(self.root, batches, keep_structure=True)
        wizard.move_files(self.root, batches, keep_structure=True)
        rc = wizard.main([
            "--source", str(self.root),
            "--remote-path", "gdrive:UC/Test",
            "--dry-run", "--yes",
        ])
        self.assertNotEqual(rc, 0)

    def test_scan_files_skips_camera_and_os_junk_when_enabled(self):
        self.clip("day1/photo.jpg", 100)
        self.clip("day1/clip.THM", 10)
        self.clip("day1/proxy.LRV", 20)
        self.clip("day1/edit.xmp", 5)
        self.clip("day1/Thumbs.db", 5)
        kept = wizard.scan_files(self.root, skip_junk=True)
        self.assertEqual([c["name"] for c in kept], ["photo.jpg"])

    def test_write_no_move_plan_leaves_source_untouched(self):
        self.clip("day1/a.jpg", 100)
        self.clip("day1/b.jpg", 200)
        clips = wizard.scan_files(self.root)
        batches = wizard.plan_batches(clips, 9_000_000_000, 150_000_000, 10_000_000_000)
        plan_dir = self.root / "_plans"
        plan_path = wizard.write_no_move_plan(self.root, batches, keep_structure=True, plan_dir=plan_dir)
        self.assertTrue(plan_path.is_file())
        data = json.loads(plan_path.read_text(encoding="utf-8"))
        self.assertEqual(len(data["batches"]), 1)
        list_file = Path(data["batches"][0]["list_file"])
        self.assertEqual(list_file.read_text(encoding="utf-8").splitlines(), ["day1/a.jpg", "day1/b.jpg"])
        # Source files stayed untouched
        self.assertTrue((self.root / "day1" / "a.jpg").is_file())
        self.assertEqual(wizard.has_existing_batches(self.root), [])

    def test_plan_batches_by_count_splits_evenly(self):
        for i in range(8):
            self.clip(f"f{i:02d}.jpg", 1000)
        clips = wizard.scan_files(self.root)
        batches = wizard.plan_batches_by_count(clips, 4)
        self.assertEqual(len(batches), 4)
        self.assertEqual([len(b["files"]) for b in batches], [2, 2, 2, 2])
        single = wizard.plan_batches_by_count(clips, 1)
        self.assertEqual(len(single), 1)
        self.assertEqual(len(single[0]["files"]), 8)


if __name__ == "__main__":
    unittest.main(verbosity=2)
