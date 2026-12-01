#!/usr/bin/env python3
"""Put files back where they came from after the upload finishes.

The wizard moves source files into ``Batch NN`` folders so each batch can be
verified independently.  This script reverses that move using the batch
manifest (or the generated ``_undo_batches.sh`` for older batches), recreates
the original sub-folders, and removes empty Batch folders.

It is deliberately tolerant of missing files: if a clip was deleted from a
Batch folder, the remaining files are still restored and the folder tree is
still rebuilt.
"""

from __future__ import annotations

import argparse
import csv
import re
import shlex
import shutil
import sys
from pathlib import Path

BATCH_RE = re.compile(r"^Batch\s+\d+", re.IGNORECASE)
METADATA_NAMES = {"_manifest.csv", "_README_upload.md", "_undo_batches.sh"}


def load_manifest(root: Path) -> list[dict]:
    path = root / "_manifest.csv"
    if not path.is_file():
        return []
    with open(path, newline="", encoding="utf-8") as fh:
        return [dict(row) for row in csv.DictReader(fh)]


def load_undo_map(root: Path) -> dict[tuple[str, str], str]:
    """Map (batch folder, basename) -> original relative path from the undo script."""
    path = root / "_undo_batches.sh"
    if not path.is_file():
        return {}
    mapping: dict[tuple[str, str], str] = {}
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line.startswith("mv "):
            continue
        try:
            parts = shlex.split(line)
        except ValueError:
            continue
        if len(parts) != 3:
            continue
        src, dst = parts[1], parts[2]
        batch, sep, rel = src.partition("/")
        if not sep:
            continue
        mapping[(batch, Path(rel).name)] = dst
    return mapping


def _rows(root: Path) -> tuple[list[dict], dict[tuple[str, str], str]]:
    rows = load_manifest(root)
    undo = load_undo_map(root)
    if rows:
        return rows, undo
    # Older runs may only have the shell undo script.
    return [
        {"batch_folder": batch, "file": Path(rel).name, "path": rel}
        for (batch, _name), rel in undo.items()
    ], undo


def _safe_destination(root: Path, rel: Path) -> Path | None:
    dest = (root / rel).resolve()
    try:
        dest.relative_to(root.resolve())
    except ValueError:
        return None
    return dest


def _cleanup_batches(root: Path) -> int:
    removed = 0
    for batch_dir in sorted(
        (p for p in root.iterdir() if p.is_dir() and BATCH_RE.match(p.name)),
        key=lambda p: len(p.parts),
        reverse=True,
    ):
        junk = list(batch_dir.rglob("._*")) + list(batch_dir.rglob(".DS_Store"))
        for item in junk:
            try:
                item.unlink()
            except OSError:
                pass
        for sub in sorted(
            (p for p in batch_dir.rglob("*") if p.is_dir()),
            key=lambda p: len(p.parts),
            reverse=True,
        ):
            try:
                sub.rmdir()
            except OSError:
                pass
        try:
            batch_dir.rmdir()
            removed += 1
        except OSError:
            pass
    return removed


def restore(root: Path, dry_run: bool = False) -> dict:
    root = root.resolve()
    rows, undo = _rows(root)
    stats = {
        "total": len(rows),
        "moved": 0,
        "missing": 0,
        "skipped": 0,
        "errors": 0,
        "dirs_removed": 0,
        "moved_bytes": 0,
    }
    if not rows:
        if not dry_run:
            stats["dirs_removed"] = _cleanup_batches(root)
        return stats

    for row in rows:
        batch_name = (row.get("batch_folder") or "").strip()
        file_name = (row.get("file") or "").strip()
        if not batch_name or not file_name:
            stats["errors"] += 1
            continue
        batch_dir = root / batch_name

        rel_raw = (row.get("rel_path") or row.get("path") or file_name).strip()
        rel = Path(rel_raw)
        # Old flat manifests only stored the basename; the undo script still
        # knows the original folder for that file.
        if ("rel_path" not in row) and len(rel.parts) == 1:
            rel = Path(undo.get((batch_name, file_name), rel_raw))

        dest = _safe_destination(root, rel)
        if dest is None:
            stats["errors"] += 1
            print(f"  ! refusing to restore outside source: {rel}", file=sys.stderr)
            continue

        # Rebuild the original folder even when the file itself was deleted.
        if not dry_run:
            dest.parent.mkdir(parents=True, exist_ok=True)

        candidates = [batch_dir / file_name]
        if rel != Path(file_name):
            candidates.append(batch_dir / rel)
        src = next((p for p in candidates if p.is_file()), None)
        if src is None:
            stats["missing"] += 1
            print(f"  · missing (already deleted?): {batch_name}/{file_name}")
            continue
        if dest.exists():
            stats["skipped"] += 1
            print(f"  · exists, not overwriting: {rel}")
            continue
        if dry_run:
            stats["moved"] += 1
            stats["moved_bytes"] += src.stat().st_size
            print(f"  would restore: {batch_name}/{file_name} -> {rel}")
            continue
        try:
            size = src.stat().st_size
            shutil.move(str(src), str(dest))
            stats["moved"] += 1
            stats["moved_bytes"] += size
        except OSError as exc:
            stats["errors"] += 1
            print(f"  ! could not restore {src}: {exc}", file=sys.stderr)

    if not dry_run:
        stats["dirs_removed"] = _cleanup_batches(root)

    return stats


def format_stats(stats: dict) -> str:
    gb = stats["moved_bytes"] / 1e9
    parts = [
        f"{stats['moved']} restored ({gb:.2f} GB)",
        f"{stats['missing']} missing",
        f"{stats['skipped']} skipped",
    ]
    if stats["errors"]:
        parts.append(f"{stats['errors']} errors")
    if stats["dirs_removed"]:
        parts.append(f"{stats['dirs_removed']} Batch folders removed")
    return " · ".join(parts)


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Restore the original folder layout after upload")
    parser.add_argument("--source", required=True, help="the event folder that contains Batch NN folders")
    parser.add_argument("--dry-run", action="store_true", help="show what would move, change nothing")
    parser.add_argument(
        "--state",
        help="optional uploader state.json to clear after a clean restore (fresh re-upload)",
    )
    args = parser.parse_args(argv)

    root = Path(args.source).expanduser()
    if not root.is_dir():
        print(f"source folder not found: {root}", file=sys.stderr)
        return 2
    print(f"Restoring: {root}")
    stats = restore(root, dry_run=args.dry_run)
    if stats["total"] == 0:
        if stats["dirs_removed"]:
            print(f"No files to move; removed {stats['dirs_removed']} empty Batch folder(s).")
        else:
            print("Nothing to restore — no manifest or Batch folders found.")
        return 0
    print(("Would restore: " if args.dry_run else "Restored: ") + format_stats(stats))
    if args.state and not args.dry_run and stats["errors"] == 0 and (
        stats["moved"] or stats["missing"] or stats["skipped"]
    ):
        state_path = Path(args.state).expanduser()
        try:
            state_path.unlink()
            print(f"Cleared the resume ledger: {state_path}")
        except FileNotFoundError:
            pass
        except OSError as exc:
            print(f"Could not clear the resume ledger: {exc}", file=sys.stderr)
    return 1 if stats["errors"] else 0


if __name__ == "__main__":
    raise SystemExit(main())
