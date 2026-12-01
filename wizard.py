#!/usr/bin/env python3
"""New Upload wizard for the Mantai Halloween footage uploader.

Takes any folder of files, splits it into "Batch NN - X.XGB" folders
(5–10 GB each, camera/sub-folder grouped), writes the manifest + README +
undo script, saves the last-used settings and history, points config.json at
the new event and launches the verified uploader.

Double-click "New Upload.command" to use it.

    python3 wizard.py                 # interactive
    python3 wizard.py --dry-run       # show the plan, change nothing
    python3 wizard.py --no-launch     # prepare folders but don't start upload

No third-party dependencies; original files are moved (renamed), never copied
or deleted, so no extra disk space is needed.
"""

from __future__ import annotations

import argparse
import csv
import hashlib
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

BASE = Path(__file__).resolve().parent
RCLONE_LOCAL = BASE / "bin" / "rclone"
RCONF = BASE / "rclone.conf"
CONFIG_PATH = BASE / "config.json"
STATE_PATH = BASE / "wizard_state.json"
BATCH_PLANS_DIR = BASE / ".batch_plans"
UPLOADER_LAUNCHER = BASE / "Start Upload.command"

DEFAULT_BATCH_GB = 9.0
MIN_BATCH_GB = 0.15
MAX_BATCH_GB = 10.0
BATCH_RE = re.compile(r"^Batch\s+\d+", re.IGNORECASE)
SKIP_NAMES = {
    ".DS_Store",
    "_manifest.csv",
    "_README_upload.md",
    "_undo_batches.sh",
    "Start Upload.command",
    "New Upload.command",
}
JUNK_EXTS = {".thm", ".lrv", ".xmp"}
JUNK_NAMES = {"thumbs.db", "desktop.ini"}
JUNK_DIRS = {".spotlight-v100", ".fseventsd"}


# --------------------------------------------------------------------- utils
def now_iso() -> str:
    return datetime.now().astimezone().isoformat(timespec="seconds")


def human_bytes(n) -> str:
    try:
        n = float(n)
    except (TypeError, ValueError):
        return "—"
    if n < 1000:
        return f"{int(n)} B"
    for unit in ("KB", "MB", "GB", "TB"):
        n /= 1000.0
        if n < 1000 or unit == "TB":
            return f"{n:.2f} {unit}"
    return f"{n:.2f} TB"


def clean_path(raw: str) -> Path:
    """Accept a path dragged into Terminal (quotes and backslash-escaped spaces)."""
    raw = (raw or "").strip().strip("'\"").replace("\\ ", " ")
    return Path(os.path.expanduser(raw))


def normalize_drive_path(raw: str, remote: str) -> str:
    raw = (raw or "").strip("\r\n").lstrip()
    prefix = f"{remote}:"
    if raw.startswith(prefix):
        rest = raw[len(prefix):]
    elif ":" in raw:
        rest = raw.split(":", 1)[1]
    else:
        rest = raw
    return prefix + rest.lstrip("/")


def remote_path_only(raw: str, remote: str) -> str:
    return normalize_drive_path(raw, remote)[len(remote) + 1:]


# ---------------------------------------------------------------- discovery
def scan_files(root: Path, skip_junk: bool = False) -> list[dict]:
    """Every real file under root, with its relative path, size and top group.

    Skips macOS/ExFAT sidecars and the helper files the wizard itself writes.
    """
    files = []
    for path in sorted(root.rglob("*")):
        if not path.is_file():
            continue
        name = path.name
        if name.startswith("._") or name.startswith(".") or name in SKIP_NAMES:
            continue
        try:
            rel = path.relative_to(root)
            size = path.stat().st_size
        except OSError:
            continue
        if any(part.startswith(".") for part in rel.parts):
            continue
        if skip_junk:
            if name.lower() in JUNK_NAMES or path.suffix.lower() in JUNK_EXTS:
                continue
            if any(part.lower() in JUNK_DIRS for part in rel.parts[:-1]):
                continue
        group = rel.parts[0] if len(rel.parts) > 1 else ""
        files.append(
            {
                "path": path,
                "rel": rel,
                "name": name,
                "size": size,
                "group": group,
            }
        )
    files.sort(key=lambda c: (c["group"].lower(), c["rel"].as_posix().lower()))
    return files


# Backwards-compatible alias for older callers/tests.
scan_clips = scan_files


def find_duplicate_names(clips: list[dict]) -> dict[str, list[str]]:
    seen: dict[str, list[str]] = {}
    for c in clips:
        seen.setdefault(c["name"].lower(), []).append(c["name"])
    return {k: v for k, v in seen.items() if len(v) > 1}


def has_existing_batches(root: Path) -> list[Path]:
    return sorted(
        (p for p in root.iterdir() if p.is_dir() and BATCH_RE.match(p.name)),
        key=lambda p: int(re.search(r"(\d+)", p.name).group(1)),
    )


def _manifest_uses_structure(root: Path) -> bool | None:
    """Detect whether an existing _manifest.csv was built with keep_structure."""
    path = root / "_manifest.csv"
    if not path.is_file():
        return None
    try:
        with open(path, newline="", encoding="utf-8") as fh:
            for row in csv.DictReader(fh):
                p = (row.get("path") or "").strip()
                f = (row.get("file") or "").strip()
                rel = (row.get("rel_path") or "").strip()
                if "/" in p:
                    return True
                if rel and "/" in rel and p == f:
                    return False
    except OSError:
        return None
    return None


def existing_layout_stats(root: Path) -> tuple[int, int, int]:
    folders = has_existing_batches(root)
    clips = 0
    total = 0
    for folder in folders:
        for c in scan_files(folder):
            clips += 1
            total += c["size"]
    return len(folders), clips, total


# ------------------------------------------------------------------ planning
def batch_name(index: int, size_bytes: int) -> str:
    gb = size_bytes / 1e9
    # 150 MB batches must not round to "0.1GB"; keep two decimals below 0.5 GB.
    return f"Batch {index:02d} - {gb:.2f}GB" if gb < 0.5 else f"Batch {index:02d} - {gb:.1f}GB"


def plan_batches(
    clips: list[dict],
    target_bytes: int,
    min_bytes: int,
    max_bytes: int,
    max_files: int | None = None,
) -> list[dict]:
    """Greedy 0.15–10 GB packing that keeps each source group contiguous.

    ``max_files`` caps how many files may share one batch (0/None = no cap).
    """
    cap = max(0, int(max_files or 0))
    ordered = sorted(
        clips, key=lambda c: (c["group"].lower(), c["rel"].as_posix().lower())
    )
    raw: list[list[dict]] = []
    cur: list[dict] = []
    cur_bytes = 0
    for c in ordered:
        size = c["size"]
        if not cur:
            cur, cur_bytes = [c], size
            continue
        full = bool(cap and len(cur) >= cap)
        if not full and cur_bytes + size <= target_bytes:
            cur.append(c)
            cur_bytes += size
        elif not full and cur_bytes < min_bytes and cur_bytes + size <= max_bytes:
            # avoid leaving a too-small batch behind
            cur.append(c)
            cur_bytes += size
        else:
            raw.append(cur)
            cur, cur_bytes = [c], size
    if cur:
        raw.append(cur)

    if len(raw) >= 2:
        last = sum(c["size"] for c in raw[-1])
        prev = sum(c["size"] for c in raw[-2])
        room = (not cap) or (len(raw[-2]) + len(raw[-1]) <= cap)
        if last < min_bytes and prev + last <= max_bytes and room:
            raw[-2].extend(raw[-1])
            raw.pop()

    batches = []
    for i, files in enumerate(raw, 1):
        total = sum(c["size"] for c in files)
        batches.append({"name": batch_name(i, total), "files": files, "bytes": total})
    return batches


def plan_batches_by_count(clips: list[dict], batch_count: int) -> list[dict]:
    """Divide clips contiguously into N roughly equal-sized batches."""
    ordered = sorted(
        clips, key=lambda c: (c["group"].lower(), c["rel"].as_posix().lower())
    )
    if not ordered:
        return []
    n = max(1, min(int(batch_count), len(ordered)))
    if n == 1:
        total = sum(c["size"] for c in ordered)
        return [{"name": batch_name(1, total), "files": ordered, "bytes": total}]

    total_bytes = sum(c["size"] for c in ordered)
    raw: list[list[dict]] = []
    idx = 0
    remaining_bytes = total_bytes
    for rem_batches in range(n, 0, -1):
        if idx >= len(ordered):
            break
        if rem_batches == 1:
            chunk = ordered[idx:]
            idx = len(ordered)
        else:
            target = remaining_bytes / rem_batches
            chunk = []
            cur_bytes = 0
            # Leave at least (rem_batches - 1) files for the remaining batches
            max_end = len(ordered) - (rem_batches - 1)
            while idx < max_end:
                c = ordered[idx]
                if chunk and cur_bytes + c["size"] > target and abs((cur_bytes + c["size"]) - target) > abs(cur_bytes - target):
                    break
                chunk.append(c)
                cur_bytes += c["size"]
                idx += 1
            remaining_bytes -= cur_bytes
        if chunk:
            raw.append(chunk)

    return [
        {"name": batch_name(i, sum(c["size"] for c in files)), "files": files, "bytes": sum(c["size"] for c in files)}
        for i, files in enumerate(raw, 1)
    ]


def total_clips(clips) -> int:
    return len(clips)


# --------------------------------------------------------------- file output
def write_manifest(root: Path, batches: list[dict], keep_structure: bool = False) -> Path:
    path = root / "_manifest.csv"
    with open(path, "w", newline="", encoding="utf-8") as fh:
        writer = csv.writer(fh)
        writer.writerow(
            ["batch_folder", "file", "bytes", "gb", "source_group", "path", "rel_path"]
        )
        for b in batches:
            for c in b["files"]:
                rel = c["rel"].as_posix() if keep_structure else c["name"]
                writer.writerow(
                    [
                        b["name"],
                        c["name"],
                        c["size"],
                        f"{c['size'] / 1e9:.3f}",
                        c["group"],
                        rel,
                        c["rel"].as_posix(),
                    ]
                )
    return path


def write_undo_script(root: Path, batches: list[dict], keep_structure: bool = False) -> Path:
    path = root / "_undo_batches.sh"
    lines = [
        "#!/bin/zsh",
        "# Move every clip from its Batch folder back to where it came from.",
        "# Run this file from the event folder if you want to undo the batching.",
        'cd "$(dirname "$0")" || exit 1',
        "",
    ]
    for b in batches:
        for c in b["files"]:
            src = (
                f"{b['name']}/{c['rel'].as_posix()}"
                if keep_structure
                else f"{b['name']}/{c['name']}"
            )
            dest = c["rel"].as_posix()
            lines.append(f"mv {shlex.quote(src)} {shlex.quote(dest)}")
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    path.chmod(0o755)
    return path


def write_readme(root: Path, batches: list[dict], remote_spec: str) -> Path:
    path = root / "_README_upload.md"
    lines = [
        "# Upload batches",
        "",
        f"Created by the New Upload wizard on {now_iso()}.",
        "",
        f"Destination folder: `{remote_spec}`",
        "",
        "| batch | clips | size |",
        "| --- | ---: | ---: |",
    ]
    for b in batches:
        lines.append(f"| {b['name']} | {len(b['files'])} | {human_bytes(b['bytes'])} |")
    lines += [
        "",
        "Files are uploaded **flat** (no Batch folder is created on Drive) and",
        "verified by filename + exact byte size. Nothing is compressed, renamed",
        "or deleted.",
        "",
        "To undo the batching: run `./_undo_batches.sh` from this folder.",
        "",
    ]
    path.write_text("\n".join(lines), encoding="utf-8")
    return path


def move_files(root: Path, batches: list[dict], keep_structure: bool = False) -> None:
    for b in batches:
        (root / b["name"]).mkdir(parents=False, exist_ok=False)
    for b in batches:
        for c in b["files"]:
            rel = c["rel"] if keep_structure else Path(c["name"])
            dst = root / b["name"] / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            if dst.exists():
                raise RuntimeError(f"destination already exists: {dst}")
            shutil.move(str(c["path"]), str(dst))


# ----------------------------------------------------------- config / state
def load_json(path: Path, default):
    try:
        with open(path, "r", encoding="utf-8") as fh:
            return json.load(fh)
    except (FileNotFoundError, json.JSONDecodeError, OSError):
        return default


def write_no_move_plan(
    root: Path,
    batches: list[dict],
    keep_structure: bool = True,
    plan_dir: Path | None = None,
) -> Path:
    """Write rclone --files-from batch lists outside the source folder (zero SSD writes)."""
    slug = hashlib.sha1(str(root.resolve()).encode("utf-8")).hexdigest()[:12]
    out_dir = (plan_dir or BATCH_PLANS_DIR) / slug
    if out_dir.exists():
        shutil.rmtree(out_dir, ignore_errors=True)
    out_dir.mkdir(parents=True, exist_ok=True)
    plan_batches = []
    for idx, b in enumerate(batches, 1):
        list_path = out_dir / f"batch_{idx:02d}.txt"
        rel_paths = [c["rel"].as_posix() for c in b["files"]]
        list_path.write_text("\n".join(rel_paths) + "\n", encoding="utf-8")
        plan_batches.append(
            {
                "name": b["name"],
                "list_file": str(list_path),
                "files": {c["rel"].as_posix(): c["size"] for c in b["files"]},
            }
        )
    plan_path = out_dir / "plan.json"
    plan_path.write_text(
        json.dumps(
            {
                "version": 1,
                "generated": now_iso(),
                "source_root": str(root.resolve()),
                "keep_structure": bool(keep_structure),
                "batches": plan_batches,
            },
            indent=2,
        ),
        encoding="utf-8",
    )
    return plan_path


def preflight_drive(remote: str, needed_bytes: int = 0) -> tuple[bool, str]:
    """Check Drive connectivity, OAuth validity, and free quota via rclone about."""
    rclone = str(RCLONE_LOCAL) if RCLONE_LOCAL.exists() else shutil.which("rclone")
    if not rclone or not RCONF.exists():
        return False, "rclone or rclone.conf missing — run Re-auth.command"
    cmd = [rclone, "about", f"{remote}:", "--config", str(RCONF), "--json"]
    try:
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
    except subprocess.TimeoutExpired:
        return False, "Google Drive pre-flight timed out — check your internet connection"
    except OSError as exc:
        return False, f"could not run rclone: {exc}"
    if res.returncode != 0:
        err = (res.stderr or res.stdout).strip()
        low = err.lower()
        if any(p in low for p in ("invalid_grant", "token expired", "couldn't fetch token", "401")):
            return False, "Google Drive login expired — run Re-auth.command"
        last = err.splitlines()[-1] if err else f"rclone exit {res.returncode}"
        return False, f"Drive unreachable: {last}"
    try:
        info = json.loads(res.stdout or "{}")
    except json.JSONDecodeError:
        return True, "Drive reachable"
    free = info.get("free")
    if isinstance(free, (int, float)) and needed_bytes > 0 and free < needed_bytes:
        return (
            False,
            f"Not enough Google Drive space: {human_bytes(free)} free, need {human_bytes(needed_bytes)}",
        )
    if isinstance(free, (int, float)):
        return True, f"Drive OK · {human_bytes(free)} free"
    return True, "Drive OK"


def update_config(
    config_path: Path,
    source_root: str,
    remote_path: str,
    keep_structure: bool | None = None,
    remote: str | None = None,
    batch_plan: str | None = None,
    skip_junk: bool | None = None,
) -> dict:
    cfg = load_json(config_path, {}) or {}
    cfg["source_root"] = str(source_root)
    if remote:
        cfg["remote"] = str(remote)
    if ":" in remote_path:
        remote_path = remote_path.split(":", 1)[1]
    cfg["remote_path"] = remote_path.lstrip("/")
    if keep_structure is not None:
        cfg["keep_structure"] = bool(keep_structure)
    if batch_plan is not None:
        cfg["batch_plan"] = str(batch_plan)
    if skip_junk is not None:
        cfg["skip_junk"] = bool(skip_junk)
    tmp = config_path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(cfg, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, config_path)
    return cfg


def load_state(path: Path = STATE_PATH) -> dict:
    state = load_json(path, {}) or {}
    state.setdefault("version", 1)
    state.setdefault("last", {})
    state.setdefault("history", [])
    return state


def save_state(state: dict, path: Path = STATE_PATH) -> None:
    tmp = path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(state, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, path)


def remember_run(state: dict, entry: dict, limit: int = 10) -> dict:
    state["last"] = dict(entry)
    state.setdefault("history", []).append(dict(entry))
    state["history"] = state["history"][-limit:]
    return state


# ---------------------------------------------------------------------- UI
def _c(text: str, code: str) -> str:
    return f"\033[{code}m{text}\033[0m" if sys.stdout.isatty() else text


def say(msg: str = "") -> None:
    print(msg, flush=True)


def ask(prompt: str, default: str | None = None) -> str:
    suffix = f" [{default}]" if default is not None else ""
    raw = input(f"{prompt}{suffix}: ").strip()
    return raw if raw else (default or "")


def confirm(prompt: str, default_yes: bool = True) -> bool:
    raw = input(f"{prompt} [{'Y/n' if default_yes else 'y/N'}]: ").strip().lower()
    if not raw:
        return default_yes
    return raw in ("y", "yes")


def fail(msg: str) -> int:
    say(_c(f"✗ {msg}", "31"))
    return 2


def print_plan(batches: list[dict], clips: list[dict]) -> None:
    groups = len({c["group"] for c in clips})
    say(
        f"Found {total_clips(clips):,} files · {human_bytes(sum(c['size'] for c in clips))}"
        f" · {groups} source group(s)"
    )
    say(f"Planned {len(batches)} batch(es):")
    for b in batches:
        say(f"  {b['name']:<26} {len(b['files']):>5} files  {human_bytes(b['bytes']):>10}")


# --------------------------------------------------------------------- main
def run(args) -> int:
    state = load_state()
    cfg = load_json(CONFIG_PATH, {}) or {}
    remote = getattr(args, "remote", None) or cfg.get("remote", "gdrive")
    if getattr(args, "remote_path", None) and ":" in args.remote_path:
        spec_remote = args.remote_path.split(":", 1)[0].strip()
        if spec_remote:
            remote = spec_remote

    say()
    say(_c("Footage Uploader — New upload", "1;36"))
    say("    Batch & verify on Google Drive. Nothing is compressed or deleted.")
    last = state.get("last") or {}
    if last:
        say(
            _c(
                f"    Last run: {last.get('when', '?')} · {last.get('clips', '?')} clips"
                f" · {human_bytes(last.get('bytes', 0))} → {last.get('remote_path', '?')}",
                "2",
            )
        )
    say()

    # 1. source folder
    if args.source:
        source_raw = args.source
    else:
        say("Drag the folder containing this event's files into this window,")
        say("or type/paste its path.")
        source_raw = ask("Source folder")
    if not source_raw:
        return fail("no source folder given")
    root = clean_path(source_raw)
    if not root.is_dir():
        return fail(f"source folder not found: {root}")
    keep_structure = bool(getattr(args, "keep_structure", False))
    skip_junk = bool(getattr(args, "skip_junk", False))
    no_move = bool(getattr(args, "no_move", False))

    existing = has_existing_batches(root)
    if existing:
        manifest_struct = _manifest_uses_structure(root)
        if manifest_struct is not None and manifest_struct != keep_structure:
            return fail(
                "existing Batch folders were created with a different folder-structure "
                "setting — run Restore first"
            )
        n_folders, n_clips, n_bytes = existing_layout_stats(root)
        say()
        say(_c(f"This folder already has {n_folders} Batch folders.", "33"))
        say(f"  {n_clips:,} files · {human_bytes(n_bytes)}")
        reuse = True if args.yes else confirm("Reuse this layout and just launch the uploader?", True)
        if not reuse:
            return fail("move the existing Batch folders out of the way first")
        if args.dry_run:
            if getattr(args, "plan_json", None):
                dest_raw = args.remote_path or state.get("last", {}).get("remote_path") or cfg.get("remote_path", "")
                dest_only = remote_path_only(dest_raw, remote) if dest_raw else ""
                ex_batches = []
                ex_clips = []
                for folder in existing:
                    fclips = scan_files(folder, skip_junk=skip_junk)
                    ex_clips.extend(fclips)
                    ex_batches.append({
                        "name": folder.name,
                        "files": fclips,
                        "bytes": sum(c["size"] for c in fclips),
                    })
                gb = args.batch_gb if args.batch_gb is not None else float(
                    state.get("last", {}).get("batch_gb", DEFAULT_BATCH_GB)
                )
                write_plan_json(
                    Path(args.plan_json).expanduser(), root, dest_only, gb,
                    max(0, int(getattr(args, "max_files", 0) or 0)),
                    ex_clips, ex_batches, keep_structure,
                )
            say()
            say(_c("Dry run — would reuse the existing layout and relaunch the uploader.", "33"))
            return 0
        if getattr(args, "preflight", False):
            ok, msg = preflight_drive(remote, needed_bytes=n_bytes)
            if not ok:
                return fail(msg)
            say(_c(f"✓ {msg}", "32"))
        return finish(root, remote, state, cfg, args, clips=n_clips, total=n_bytes,
                      reused=True, keep_structure=keep_structure, batch_plan="", skip_junk=skip_junk)

    clips = scan_files(root, skip_junk=skip_junk)
    if not clips:
        return fail(f"no files found under {root}")
    has_subfolders = any(len(c["rel"].parts) > 1 for c in clips)
    if no_move and not keep_structure and has_subfolders:
        # rclone --files-from preserves relative paths; fall back to Batch folders for flat nested uploads
        no_move = False
        say(_c("Note: flat upload with subfolders uses Batch folders (turn on Keep structure for zero-move).", "33"))
    dups = find_duplicate_names(clips)
    if dups and not keep_structure:
        say(_c("✗ duplicate filenames would collide in the flat Drive folder:", "31"))
        for name, paths in list(dups.items())[:10]:
            say(f"   {name} ({len(paths)} copies)")
        return 2

    # 2. destination
    default_dest = state.get("last", {}).get("remote_path") or cfg.get("remote_path", "")
    if args.remote_path:
        dest_raw = args.remote_path
    elif args.yes:
        dest_raw = default_dest
    else:
        say()
        say("Drive destination (press Enter to reuse the last one).")
        dest_raw = ask("Destination", default_dest)
    if not dest_raw:
        return fail("no Drive destination given")
    dest_spec = normalize_drive_path(dest_raw, remote)
    dest_only = remote_path_only(dest_raw, remote)
    if not dest_only:
        return fail("Drive destination needs a folder path, e.g. UC/2026/My Event/Videos")

    # 3. batch size
    if args.batch_gb is not None:
        gb = args.batch_gb
    elif args.yes:
        gb = float(state.get("last", {}).get("batch_gb", DEFAULT_BATCH_GB))
    else:
        raw = ask("Batch size in GB (0.15–10; 0.15 = 150 MB)", f"{state.get('last', {}).get('batch_gb', DEFAULT_BATCH_GB):g}")
        try:
            gb = float(raw)
        except ValueError:
            return fail("batch size must be a number")
    if not (MIN_BATCH_GB <= gb <= MAX_BATCH_GB):
        return fail(f"batch size must be between {MIN_BATCH_GB:g} and {MAX_BATCH_GB:g} GB")

    max_files = max(0, int(getattr(args, "max_files", 0) or 0))
    batch_count = max(0, int(getattr(args, "batch_count", 0) or 0))
    if batch_count >= 1:
        batches = plan_batches_by_count(clips, batch_count)
    else:
        target = int(gb * 1e9)
        min_bytes = int(MIN_BATCH_GB * 1e9)
        max_bytes = int(MAX_BATCH_GB * 1e9)
        batches = plan_batches(clips, target, min_bytes, max_bytes, max_files=max_files)
    say()
    print_plan(batches, clips)
    if getattr(args, "plan_json", None):
        write_plan_json(Path(args.plan_json).expanduser(), root, dest_only, gb,
                        max_files, clips, batches, keep_structure)

    if args.dry_run:
        say()
        say(_c("Dry run — nothing was created, moved or changed.", "33"))
        return 0

    total_bytes = sum(c["size"] for c in clips)
    if getattr(args, "preflight", False):
        ok, msg = preflight_drive(remote, needed_bytes=total_bytes)
        if not ok:
            return fail(msg)
        say(_c(f"✓ {msg}", "32"))

    say()
    say(f"Destination: {dest_spec}")
    if no_move:
        say("Zero-move mode: files stay untouched in place (rclone --files-from).")
        if not args.yes and not confirm("Start uploading directly from this folder?"):
            say("Cancelled — nothing changed.")
            return 0
        plan_path = write_no_move_plan(root, batches, keep_structure=keep_structure)
        say(f"  wrote batch plan: {plan_path.name} ({len(batches)} batch list(s))")
        return finish(
            root, remote, state, cfg, args,
            clips=len(clips), total=total_bytes,
            reused=False, dest_only=dest_only, dest_spec=dest_spec,
            keep_structure=keep_structure, batch_plan=str(plan_path), skip_junk=skip_junk,
        )

    say(f"Files will be MOVED into the Batch folders (same disk, instant; no extra space).")
    if not args.yes and not confirm("Create these batches and start the upload?"):
        say("Cancelled — nothing changed.")
        return 0

    # 4. write metadata first (undo file before any move), then move
    try:
        manifest = write_manifest(root, batches, keep_structure=keep_structure)
        undo = write_undo_script(root, batches, keep_structure=keep_structure)
        readme = write_readme(root, batches, dest_spec)
        say(f"  wrote {manifest.name}, {readme.name}, {undo.name}")
        say(f"  moving {len(clips):,} files…")
        move_files(root, batches, keep_structure=keep_structure)
    except (OSError, RuntimeError) as exc:
        say(_c(f"✗ {exc}", "31"))
        say(f"  partial undo file: {root / '_undo_batches.sh'}")
        return 2

    clipped = sum(1 for b in batches for c in b["files"])
    if clipped != len(clips):
        return fail(f"moved {clipped} of {len(clips)} files — check {root}")

    return finish(
        root, remote, state, cfg, args,
        clips=len(clips), total=total_bytes,
        reused=False, dest_only=dest_only, dest_spec=dest_spec,
        keep_structure=keep_structure, batch_plan="", skip_junk=skip_junk,
    )


def finish(root, remote, state, cfg, args, *, clips, total, reused,
           dest_only=None, dest_spec=None, keep_structure=False,
           batch_plan: str = "", skip_junk: bool = False) -> int:
    if dest_only is None:
        default_dest = state.get("last", {}).get("remote_path") or cfg.get("remote_path", "")
        if args.remote_path:
            dest_raw = args.remote_path
        elif args.yes:
            dest_raw = default_dest
        else:
            dest_raw = ask("Drive destination", default_dest)
        if not dest_raw:
            return fail("no Drive destination given")
        dest_spec = normalize_drive_path(dest_raw, remote)
        dest_only = remote_path_only(dest_raw, remote)

    update_config(
        CONFIG_PATH, root, dest_only,
        keep_structure=keep_structure, remote=remote,
        batch_plan=batch_plan, skip_junk=skip_junk,
    )
    entry = {
        "when": now_iso(),
        "source": str(root),
        "remote": remote,
        "remote_path": dest_only,
        "clips": clips,
        "bytes": total,
        "batch_gb": getattr(args, "batch_gb", None) or state.get("last", {}).get("batch_gb", DEFAULT_BATCH_GB),
        "max_files": max(0, int(getattr(args, "max_files", 0) or 0)),
        "reused_layout": reused,
        "keep_structure": bool(keep_structure),
        "verified": False,
        "dest_url": "",
    }
    remember_run(state, entry)
    save_state(state)

    say()
    say(_c("✓ Ready.", "32"))
    say(f"  config.json → source: {root}")
    say(f"  config.json → Drive : {dest_spec}")

    if args.no_launch:
        say("  launch skipped (--no-launch); double-click Start Upload.command when ready.")
        return 0

    say("  starting the uploader…")
    time.sleep(0.4)
    try:
        os.execv("/bin/zsh", ["/bin/zsh", str(UPLOADER_LAUNCHER)])
    except OSError as exc:
        say(_c(f"could not start the uploader automatically: {exc}", "31"))
        say(f"double-click: {UPLOADER_LAUNCHER}")
        return 1


def write_plan_json(path: Path, root: Path, dest_only: str, gb: float,
                    max_files: int, clips: list[dict], batches: list[dict],
                    keep_structure: bool) -> None:
    dups = find_duplicate_names(clips)
    try:
        free = shutil.disk_usage(root).free
    except OSError:
        free = 0
    payload = {
        "generated": now_iso(),
        "source": str(root),
        "remote_path": dest_only,
        "batch_gb": gb,
        "max_files": max_files,
        "keep_structure": bool(keep_structure),
        "total_files": len(clips),
        "total_bytes": sum(c["size"] for c in clips),
        "batch_count": len(batches),
        "duplicate_files": len(dups),
        "duplicate_names": sorted(dups)[:50],
        "free_bytes": free,
        "batches": [
            {
                "name": b["name"],
                "files": len(b["files"]),
                "bytes": b["bytes"],
            }
            for b in batches
        ],
    }
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2), encoding="utf-8")


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Prepare a new footage upload")
    parser.add_argument("--source", help="folder containing this event's MP4 clips")
    parser.add_argument("--remote-path", help="Drive destination (gdrive:path or path)")
    parser.add_argument("--batch-gb", type=float, help="batch size in GB (0.15–10, default 9; 0.15 = 150 MB)")
    parser.add_argument("--batch-count", type=int, default=0,
                        help="auto-split total size evenly into N batches (overrides --batch-gb)")
    parser.add_argument("--max-files", type=int, default=0,
                        help="maximum files per batch (0 = no limit)")
    parser.add_argument("--plan-json", default=None,
                        help="write the computed preflight plan to this JSON file")
    parser.add_argument("--dry-run", action="store_true", help="show the plan only")
    parser.add_argument("--no-launch", action="store_true", help="do not start the uploader")
    parser.add_argument("--yes", action="store_true", help="assume yes for confirmations")
    parser.add_argument("--keep-structure", action="store_true", help="keep the source folder tree on Drive")
    parser.add_argument("--no-move", action="store_true", help="upload directly via --files-from without moving local files")
    parser.add_argument("--skip-junk", action="store_true", help="skip camera/OS junk (.THM, .LRV, .xmp, Thumbs.db)")
    parser.add_argument("--remote", default=None, help="rclone remote name (default from config.json)")
    parser.add_argument("--preflight", action="store_true", help="check Drive auth and free quota before preparing")
    args = parser.parse_args(argv)
    try:
        return run(args)
    except KeyboardInterrupt:
        say()
        say("Cancelled.")
        return 130
    except EOFError:
        say()
        say("Cancelled.")
        return 130


if __name__ == "__main__":
    sys.exit(main())
