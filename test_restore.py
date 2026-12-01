#!/usr/bin/env python3
"""Tests for restoring the original folder layout after upload."""

import contextlib
import io
import tempfile
import unittest
from pathlib import Path

import restore
import wizard


class RestoreTestBase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def clip(self, rel, size=10):
        p = self.root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(b"x" * size)
        return p

    def batch(self, keep_structure=False, sizes=(10, 20)):
        self.clip("cardA/one.MP4", sizes[0])
        self.clip("cardB/sub/two.MP4", sizes[1])
        clips = wizard.scan_files(self.root)
        batches = wizard.plan_batches(clips, 9_000_000_000, 5_000_000_000, 10_000_000_000)
        wizard.write_manifest(self.root, batches, keep_structure=keep_structure)
        wizard.write_undo_script(self.root, batches)
        wizard.move_files(self.root, batches, keep_structure=keep_structure)
        return batches


class TestRestore(RestoreTestBase):
    def test_restores_flat_batches_to_original_paths(self):
        self.batch()
        stats = restore.restore(self.root)
        self.assertEqual(stats["moved"], 2)
        self.assertEqual(stats["missing"], 0)
        self.assertTrue((self.root / "cardA" / "one.MP4").is_file())
        self.assertTrue((self.root / "cardB" / "sub" / "two.MP4").is_file())
        self.assertFalse(any(p.name.startswith("Batch") for p in self.root.iterdir()))

    def test_restores_structure_batches(self):
        self.batch(keep_structure=True)
        stats = restore.restore(self.root)
        self.assertEqual(stats["moved"], 2)
        self.assertTrue((self.root / "cardA" / "one.MP4").is_file())
        self.assertTrue((self.root / "cardB" / "sub" / "two.MP4").is_file())
        self.assertFalse(any(p.name.startswith("Batch") for p in self.root.iterdir()))

    def test_deleted_file_is_tolerated_and_rest_of_batch_restores(self):
        batches = self.batch()
        batch_dir = self.root / batches[0]["name"]
        (batch_dir / "one.MP4").unlink()
        stats = restore.restore(self.root)
        self.assertEqual(stats["missing"], 1)
        self.assertEqual(stats["moved"], 1)
        self.assertTrue((self.root / "cardB" / "sub" / "two.MP4").is_file())
        self.assertFalse((self.root / "cardA" / "one.MP4").exists())
        self.assertFalse(batch_dir.exists())

    def test_does_not_overwrite_existing_file(self):
        self.batch()
        existing = self.root / "cardA" / "one.MP4"
        existing.parent.mkdir(parents=True, exist_ok=True)
        existing.write_bytes(b"keep")
        stats = restore.restore(self.root)
        self.assertEqual(stats["skipped"], 1)
        self.assertEqual(existing.read_bytes(), b"keep")

    def test_dry_run_changes_nothing(self):
        self.batch()
        stats = restore.restore(self.root, dry_run=True)
        self.assertEqual(stats["moved"], 2)
        self.assertFalse((self.root / "cardA" / "one.MP4").exists())
        self.assertTrue(any(p.name.startswith("Batch") for p in self.root.iterdir()))

    def test_falls_back_to_undo_script_without_manifest(self):
        self.batch()
        (self.root / "_manifest.csv").unlink()
        stats = restore.restore(self.root)
        self.assertEqual(stats["moved"], 2)
        self.assertTrue((self.root / "cardA" / "one.MP4").is_file())
        self.assertTrue((self.root / "cardB" / "sub" / "two.MP4").is_file())

    def test_nothing_to_restore(self):
        stats = restore.restore(self.root)
        self.assertEqual(stats["total"], 0)
        self.assertEqual(stats["moved"], 0)

    def test_empty_batch_folder_is_removed_without_manifest(self):
        empty = self.root / "Batch 01 - 2.5GB"
        empty.mkdir()
        (empty / "._junk").write_bytes(b"x")
        stats = restore.restore(self.root)
        self.assertEqual(stats["dirs_removed"], 1)
        self.assertFalse(empty.exists())

    def test_cli_clears_state_after_clean_restore(self):
        self.batch()
        state = self.root / "state.json"
        state.write_text("{}", encoding="utf-8")
        with contextlib.redirect_stdout(io.StringIO()):
            rc = restore.main(["--source", str(self.root), "--state", str(state)])
        self.assertEqual(rc, 0)
        self.assertFalse(state.exists())
        self.assertTrue((self.root / "cardA" / "one.MP4").is_file())


if __name__ == "__main__":
    unittest.main()
