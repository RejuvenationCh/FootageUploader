#!/usr/bin/env python3
"""Mantai Halloween 2026 -> Google Drive batch uploader.

Uploads every clip inside each local "Batch NN - x.xGB" folder FLAT into the
Drive folder set in config.json (no batch subfolders are created on Drive),
then verifies name + size for every single clip, keeps a ledger so a re-run
resumes exactly where it stopped, and retries transient network failures.

Nothing is ever deleted on either side.

Interactive keys:
    space  start / pause (pause stops the current rclone run; resume continues)
    a      toggle auto-advance   n  upload the next queued batch
    v      re-check Drive now    r  reset failed batches and retry
    o      open the Drive folder in the browser
    q      quit (progress is saved; relaunch to resume)

Run:  python3 uploader.py             (TUI)
      python3 uploader.py --headless  (plain log, still uploads)
      python3 uploader.py --verify    (check only, uploads nothing)
"""

from __future__ import annotations

import argparse
import configparser
import csv
import hashlib
import json
import os
import queue
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import deque
from datetime import datetime, timedelta
from pathlib import Path

try:
    import curses
except Exception:  # pragma: no cover - only missing on non-unix
    curses = None


BASE = Path(__file__).resolve().parent
RCLONE_LOCAL = BASE / "bin" / "rclone"
RCONF = BASE / "rclone.conf"
CONFIG_PATH = BASE / "config.json"
STATE_PATH = BASE / "state.json"
LOG_PATH = BASE / "upload.log"

SKIP_FILES = {
    ".DS_Store",
    "_manifest.csv",
    "_README_upload.md",
    "_undo_batches.sh",
    "Start Upload.command",
    "New Upload.command",
}

JUNK_EXTS = {".thm", ".lrv", ".xmp"}
JUNK_NAMES = {"thumbs.db", "desktop.ini"}
JUNK_EXCLUDES = ("*.THM", "*.thm", "*.LRV", "*.lrv", "*.xmp", "*.XMP", "Thumbs.db", "desktop.ini")

DEFAULT_CONFIG = {
    "source_root": "",
    "remote": "gdrive",
    "remote_path": "",
    "transfers": 6,
    "checkers": 16,
    "chunk_size": "128M",
    "auto_advance": True,
    "autostart": True,
    "keep_structure": False,
    "max_retries": 6,
    "bwlimit": "",
    "verify_checksums": False,
    "report_dir": "",
    "schedule_at": "",
    "status_path": "",
    "public_viewer": True,
    "batch_workers": 1,
    "batch_plan": "",
    "skip_junk": False,
    "web_jpeg": 0,
}


DRIVE_FOLDER_URL_RE = re.compile(
    r"(?:drive\.google\.com/(?:drive/(?:u/\d+/)?folders/|open\?id=)|^id:)([A-Za-z0-9_-]{10,})"
)


def extract_drive_folder_id(raw: str) -> str | None:
    """Extract a Google Drive folder ID from a Drive URL or 'id:<ID>' spec."""
    m = DRIVE_FOLDER_URL_RE.search((raw or "").strip())
    return m.group(1) if m else None


def list_remotes(rconf: Path = RCONF) -> list[str]:
    """Return all configured remote names from rclone.conf."""
    cp = configparser.ConfigParser()
    try:
        cp.read(rconf, encoding="utf-8")
    except OSError:
        return []
    return list(cp.sections())


def preflight_drive(
    rclone: str,
    rconf: Path,
    remote: str,
    needed_bytes: int = 0,
) -> tuple[bool, str, int | None]:
    """Verify Drive reachability, OAuth token, and free quota via rclone about."""
    if not rconf.exists():
        return False, "rclone.conf missing — run Re-auth.command", None
    cmd = [rclone, "about", f"{remote}:", "--config", str(rconf), "--json"]
    try:
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
    except subprocess.TimeoutExpired:
        return False, "Google Drive pre-flight timed out — check internet connection", None
    except OSError as exc:
        return False, f"could not run rclone: {exc}", None
    if res.returncode != 0:
        err = (res.stderr or res.stdout).strip()
        low = err.lower()
        if any(p in low for p in ("invalid_grant", "token expired", "couldn't fetch token", "401")):
            return False, "Google Drive login expired — run Re-auth.command", None
        last = err.splitlines()[-1] if err else f"rclone exit {res.returncode}"
        return False, f"Drive unreachable: {last}", None
    free = None
    try:
        info = json.loads(res.stdout or "{}")
        if isinstance(info.get("free"), (int, float)):
            free = int(info["free"])
    except json.JSONDecodeError:
        pass
    if free is not None and needed_bytes > 0 and free < needed_bytes:
        return (
            False,
            f"Not enough Google Drive space: {human_bytes(free)} free, need {human_bytes(needed_bytes)}",
            free,
        )
    msg = f"Drive OK ({remote}:) · {human_bytes(free)} free" if free is not None else f"Drive OK ({remote}:)"
    return True, msg, free


def prepare_web_jpeg_copy(src: Path, dst: Path, max_px: int = 2048, quality: int = 82) -> Path:
    """Create a compressed JPEG copy using macOS sips; non-JPEGs are symlinked untouched."""
    dst.parent.mkdir(parents=True, exist_ok=True)
    if src.suffix.lower() in (".jpg", ".jpeg") and shutil.which("sips"):
        res = subprocess.run(
            [
                "sips",
                "-Z",
                str(max_px),
                "-s",
                "format",
                "jpeg",
                "-s",
                "formatOptions",
                str(quality),
                str(src),
                "--out",
                str(dst),
            ],
            capture_output=True,
            text=True,
            timeout=60,
        )
        if res.returncode == 0 and dst.is_file():
            return dst
    shutil.copy2(src, dst)
    return dst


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


def human_speed(n) -> str:
    if not n:
        return "—"
    return human_bytes(n) + "/s"


def human_eta(sec) -> str:
    try:
        sec = int(sec)
    except (TypeError, ValueError):
        return "—"
    if sec <= 0:
        return "—"
    if sec >= 3600:
        return f"{sec // 3600}h {(sec % 3600) // 60:02d}m"
    if sec >= 60:
        return f"{sec // 60}m {sec % 60:02d}s"
    return f"{sec}s"


def load_json(path: Path, default):
    try:
        with open(path, "r", encoding="utf-8") as fh:
            return json.load(fh)
    except FileNotFoundError:
        return default
    except (json.JSONDecodeError, OSError):
        return default


def clean_logs(log_path: Path, reports_dir: Path) -> int:
    """Delete upload.log and report CSVs; never touches the resume ledger."""
    removed = 0
    try:
        log_path.unlink()
        removed += 1
    except FileNotFoundError:
        pass
    except OSError:
        pass
    if reports_dir.is_dir():
        for path in reports_dir.iterdir():
            if path.is_file() and path.suffix.lower() == ".csv":
                try:
                    path.unlink()
                    removed += 1
                except OSError:
                    pass
    return removed


def load_config(path: Path) -> dict:
    cfg = dict(DEFAULT_CONFIG)
    cfg.update(load_json(path, {}) or {})
    return cfg


def apply_cli_overrides(cfg: dict, args) -> dict:
    """Apply command-line switches that override config.json values."""
    if getattr(args, "start", False):
        cfg["autostart"] = True
    transfers = getattr(args, "transfers", None)
    if transfers:
        cfg["transfers"] = int(transfers)
    bwlimit = getattr(args, "bwlimit", None)
    if bwlimit is not None:
        cfg["bwlimit"] = str(bwlimit)
    report = getattr(args, "report", None)
    if report:
        cfg["report_dir"] = str(report)
    schedule = getattr(args, "schedule", None)
    if schedule:
        cfg["schedule_at"] = str(schedule)
    if getattr(args, "checksums", False):
        cfg["verify_checksums"] = True
    status = getattr(args, "status", None)
    if status:
        cfg["status_path"] = str(status)
    public_viewer = getattr(args, "public_viewer", None)
    if public_viewer is not None:
        cfg["public_viewer"] = bool(public_viewer)
    workers = getattr(args, "batch_workers", None)
    if workers is not None:
        cfg["batch_workers"] = max(1, min(4, int(workers)))
    remote = getattr(args, "remote", None)
    if remote:
        cfg["remote"] = str(remote)
    batch_plan = getattr(args, "batch_plan", None)
    if batch_plan is not None:
        cfg["batch_plan"] = str(batch_plan)
    if getattr(args, "skip_junk", False):
        cfg["skip_junk"] = True
    web_jpeg = getattr(args, "web_jpeg", None)
    if web_jpeg is not None:
        cfg["web_jpeg"] = max(0, int(web_jpeg))
    return cfg


def next_run_time(at: str, now: datetime | None = None) -> datetime:
    """Next local datetime for an 'HH:MM' schedule (today if still ahead)."""
    now = now or datetime.now()
    hour, minute = (int(part) for part in at.strip().split(":", 1))
    when = now.replace(hour=hour, minute=minute, second=0, microsecond=0)
    if when <= now:
        when = when.replace(day=when.day) + timedelta(days=1)
    return when


def load_manifest(root: Path) -> dict:
    """{batch_folder: {file: bytes}} from _manifest.csv written by the batcher."""
    path = root / "_manifest.csv"
    out: dict[str, dict[str, int]] = {}
    if not path.exists():
        return out
    try:
        with open(path, newline="", encoding="utf-8") as fh:
            for row in csv.DictReader(fh):
                batch = (row.get("batch_folder") or "").strip()
                name = (row.get("path") or row.get("file") or "").strip()
                if not batch or not name:
                    continue
                try:
                    size = int(row.get("bytes") or 0)
                except ValueError:
                    continue
                out.setdefault(batch, {})[name] = size
    except OSError:
        pass
    return out


class RcloneError(RuntimeError):
    pass


class App:
    def __init__(self, cfg: dict, config_path: Path = CONFIG_PATH):
        self.cfg = cfg
        self.config_path = config_path
        self.rclone = RCLONE_LOCAL if RCLONE_LOCAL.exists() else shutil.which("rclone")
        if not self.rclone:
            raise SystemExit(
                "rclone binary not found. Expected it at bin/rclone next to uploader.py"
            )
        self.rclone = str(self.rclone)

        self.lock = threading.RLock()
        self.cv = threading.Condition(self.lock)
        self.batches: list[dict] = []
        self.expected: dict[str, dict[str, int]] = {}
        self.quit = False
        self.armed = bool(cfg.get("autostart", True))
        self.auto = bool(cfg.get("auto_advance", True))
        self.manual_single = False
        self.force_verify = False
        self.phase = "starting"
        self.status_msg = "Starting…"
        self.current: dict | None = None
        self.proc: subprocess.Popen | None = None
        self.procs: set[subprocess.Popen] = set()
        self.pause_requested = False
        self.worker_failed = False
        self.remote_lock = threading.Lock()
        self.public_lock = threading.Lock()
        self.logs: deque = deque(maxlen=4)
        self.last_error = ""
        self.remote_count = 0
        self.remote_bytes = 0
        self.local_ok = False
        self.dest_url = ""
        self.dest_id = ""
        self.public_ensured = False
        self.worker: threading.Thread | None = None
        self.ready = False
        self.state = load_json(STATE_PATH, {"batches": {}}) or {"batches": {}}
        self.remote_hashes: dict[str, list[str]] = {}
        self.local_hashes: dict[str, str] = {}
        report_dir = str(cfg.get("report_dir") or "").strip()
        if report_dir:
            stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
            self.report_path = Path(report_dir).expanduser() / f"upload-report-{stamp}.csv"
        else:
            self.report_path = None
        status_path = str(cfg.get("status_path") or "").strip()
        self.status_path = Path(status_path).expanduser() if status_path else None
        self._last_snap_sig = None
        self._run_started_at = time.time()

    # ------------------------------------------------------------------ log
    def log(self, msg: str) -> None:
        stamp = datetime.now().strftime("%H:%M:%S")
        with self.lock:
            self.logs.append(f"{stamp}  {msg}")
        try:
            with open(LOG_PATH, "a", encoding="utf-8") as fh:
                fh.write(f"{now_iso()}  {msg}\n")
        except OSError:
            pass

    def save_state(self) -> None:
        data = {
            "version": 1,
            "updated": now_iso(),
            "source_root": str(self.cfg.get("source_root", "")),
            "batches": {
                b["name"]: {
                    "status": b["status"],
                    "clips": b["count"],
                    "bytes": b["bytes"],
                    "verified_at": b.get("verified_at"),
                }
                for b in self.batches
            },
        }
        tmp = STATE_PATH.with_suffix(".tmp")
        try:
            tmp.write_text(json.dumps(data, indent=1), encoding="utf-8")
            os.replace(tmp, STATE_PATH)
        except OSError:
            pass

    def _is_junk(self, name: str, rel_parts: tuple[str, ...] = ()) -> bool:
        if not self.cfg.get("skip_junk"):
            return False
        low = name.lower()
        if low in JUNK_NAMES or Path(low).suffix in JUNK_EXTS:
            return True
        return any(p.lower() in (".spotlight-v100", ".fseventsd") for p in rel_parts[:-1])

    def _discover_from_plan(self, root: Path, plan_path: Path) -> list[dict] | None:
        """Load zero-move batches from a wizard --no-move plan.json if it matches root."""
        data = load_json(plan_path, None)
        if not isinstance(data, dict):
            return None
        if str(Path(data.get("source_root", "")).resolve()) != str(root.resolve()):
            return None
        batches = []
        self.expected = {}
        for idx, entry in enumerate(data.get("batches") or [], 1):
            name = str(entry.get("name") or f"Batch {idx:02d}")
            list_file = str(entry.get("list_file") or "")
            exp_files = entry.get("files") or {}
            self.expected[name] = {k: int(v) for k, v in exp_files.items()}
            files = {}
            for rel in exp_files:
                p = root / rel
                if p.is_file():
                    try:
                        files[rel] = p.stat().st_size
                    except OSError:
                        pass
            batches.append(
                {
                    "idx": idx,
                    "name": name,
                    "dir": root,
                    "list_file": list_file,
                    "files": files,
                    "count": len(files),
                    "bytes": sum(files.values()),
                    "other_files": 0,
                    "status": "pending",
                    "retries": 0,
                    "done": 0,
                    "speed": 0.0,
                    "eta": None,
                    "present": 0,
                    "present_bytes": 0,
                    "dups": 0,
                    "msg": "",
                    "verified_at": None,
                    "started_at": None,
                    "local_ok": True,
                }
            )
        return batches

    # ------------------------------------------------------------- discovery
    def discover(self) -> None:
        root = Path(self.cfg["source_root"])
        if not root.is_dir():
            raise RcloneError(f"source folder not available: {root}")
        plan_raw = str(self.cfg.get("batch_plan") or "").strip()
        batches = None
        if plan_raw:
            plan_path = Path(plan_raw).expanduser()
            if plan_path.is_file():
                batches = self._discover_from_plan(root, plan_path)

        if batches is None:
            self.expected = load_manifest(root)
            dirs = [
                p
                for p in sorted(root.iterdir())
                if p.is_dir() and re.match(r"Batch\s+\d+", p.name)
            ]
            dirs.sort(key=lambda p: int(re.search(r"(\d+)", p.name).group(1)))

            seen = set()
            batches = []
            for idx, folder in enumerate(dirs, 1):
                files, other = {}, 0
                if self.keep_structure():
                    for f in sorted(folder.rglob("*")):
                        if not f.is_file():
                            continue
                        rel = f.relative_to(folder)
                        if any(part.startswith(".") for part in rel.parts):
                            continue
                        if rel.name.startswith("._") or rel.name in SKIP_FILES:
                            continue
                        if self._is_junk(rel.name, rel.parts):
                            continue
                        try:
                            files[rel.as_posix()] = f.stat().st_size
                        except OSError:
                            pass
                else:
                    for f in sorted(folder.iterdir()):
                        if not f.is_file():
                            continue
                        if f.name.startswith(".") or f.name in SKIP_FILES:
                            continue
                        if self._is_junk(f.name):
                            continue
                        try:
                            files[f.name] = f.stat().st_size
                        except OSError:
                            pass
                name = folder.name
                seen.add(name)
                batches.append(
                    {
                        "idx": idx,
                        "name": name,
                        "dir": folder,
                        "files": files,
                        "count": len(files),
                        "bytes": sum(files.values()),
                        "other_files": other,
                        "status": "pending",
                        "retries": 0,
                        "done": 0,
                        "speed": 0.0,
                        "eta": None,
                        "present": 0,
                        "present_bytes": 0,
                        "dups": 0,
                        "msg": "",
                        "verified_at": None,
                        "started_at": None,
                        "local_ok": True,
                    }
                )

            # manifest entries whose folder is missing on disk
            for name in self.expected:
                if name not in seen:
                    batches.append(
                        {
                            "idx": len(batches) + 1,
                            "name": name,
                            "dir": root / name,
                            "files": {},
                            "count": 0,
                            "bytes": 0,
                            "other_files": 0,
                            "status": "local_error",
                            "retries": 0,
                            "done": 0,
                            "speed": 0.0,
                            "eta": None,
                            "present": 0,
                            "present_bytes": 0,
                            "dups": 0,
                            "msg": "folder missing on disk",
                            "verified_at": None,
                            "started_at": None,
                            "local_ok": False,
                        }
                    )

        # restore ledger, then re-validate locally (only for this same source)
        saved_state = self.state if isinstance(self.state, dict) else {}
        same_source = (
            str(saved_state.get("source_root") or "")
            == str(self.cfg.get("source_root", ""))
        )
        saved = (saved_state.get("batches") or {}) if same_source else {}
        for b in batches:
            old = saved.get(b["name"]) or {}
            if b["local_ok"] and b["count"]:
                b["status"] = old.get("status") if old.get("status") in ("verified", "pending") else "pending"
                b["verified_at"] = old.get("verified_at")
        self.batches = batches
        self.local_check()

    def local_check(self) -> None:
        ok_all = True
        for b in self.batches:
            exp = self.expected.get(b["name"])
            if exp is None:
                b["local_ok"] = b["count"] > 0
                if not b["count"]:
                    b["status"] = "local_error"
                    b["msg"] = "no files in folder"
                    ok_all = False
                continue
            exp_count, exp_bytes = len(exp), sum(exp.values())
            if b["count"] != exp_count or b["bytes"] != exp_bytes:
                b["local_ok"] = False
                b["status"] = "local_error"
                b["msg"] = (
                    f"{b['count']}/{exp_count} files, "
                    f"{human_bytes(b['bytes'])} vs {human_bytes(exp_bytes)}"
                )
                ok_all = False
            else:
                b["local_ok"] = True
                if b["status"] == "local_error":
                    b["status"] = "pending"
                    b["msg"] = ""
        self.local_ok = ok_all and bool(self.batches)

    def total_bytes(self) -> int:
        return sum(b["bytes"] for b in self.batches)

    def total_clips(self) -> int:
        return sum(b["count"] for b in self.batches)

    # ------------------------------------------------------------- rclone io
    def _root_folder_id(self) -> str:
        rp = str(self.cfg.get("remote_path") or "").strip()
        if rp.startswith("id:"):
            return rp[3:].strip("/")
        return ""

    def dest_root(self) -> str:
        if self._root_folder_id():
            return f"{self.cfg['remote']}:"
        return f"{self.cfg['remote']}:{self.cfg['remote_path']}"

    def _rclone_drive_args(self) -> list[str]:
        fid = self._root_folder_id()
        return ["--drive-root-folder-id", fid] if fid else []

    def keep_structure(self) -> bool:
        return bool(self.cfg.get("keep_structure", False))

    def _lsjson(self, spec: str, recursive: bool = False) -> list:
        cmd = [
            self.rclone,
            "lsjson",
            spec,
            "--config",
            str(RCONF),
            *self._rclone_drive_args(),
            "--files-only",
            "--no-mimetype",
            "--no-modtime",
            "--fast-list",
        ]
        if self.cfg.get("verify_checksums"):
            cmd.append("--hash")
        if recursive:
            cmd.append("-R")
        try:
            res = subprocess.run(cmd, capture_output=True, text=True, timeout=600)
        except subprocess.TimeoutExpired:
            raise RcloneError("Drive listing timed out")
        if res.returncode != 0:
            combined = (res.stderr or res.stdout).strip()
            if "directory not found" in combined.lower():
                return []
            text = combined.splitlines()
            raise RcloneError(text[-1] if text else f"rclone exit {res.returncode}")
        try:
            return json.loads(res.stdout or "[]")
        except json.JSONDecodeError:
            raise RcloneError("unexpected listing output from rclone")

    def remote_index(self):
        structure = self.keep_structure()
        items = self._lsjson(self.dest_root(), recursive=structure)
        index: dict[str, list[int]] = {}
        hashes: dict[str, list[str]] = {}
        total_bytes = 0
        for it in items:
            try:
                size = int(it.get("Size") or 0)
            except (TypeError, ValueError):
                size = 0
            key = it.get("Path", "") if structure else it.get("Name", "")
            index.setdefault(key, []).append(size)
            md5 = ((it.get("Hashes") or {}).get("md5") or "").lower()
            if md5:
                hashes.setdefault(key, []).append(md5)
            total_bytes += size
        self.remote_hashes = hashes
        return index, len(items), total_bytes

    def _local_md5(self, path: Path) -> str:
        digest = hashlib.md5()
        with open(path, "rb") as fh:
            for chunk in iter(lambda: fh.read(4 * 1024 * 1024), b""):
                digest.update(chunk)
        return digest.hexdigest()

    def _local_hashes_for(self, b: dict) -> dict[str, str]:
        out = {}
        for name in b["files"]:
            try:
                out[name] = self._local_md5(Path(b["dir"]) / name)
            except OSError:
                out[name] = ""
        return out

    def _check(
        self,
        b: dict,
        index: dict,
        remote_hashes: dict | None = None,
        local_hashes: dict | None = None,
    ) -> dict:
        missing, wrong, hash_wrong, hash_missing, dups = [], [], [], [], {}
        present = pbytes = 0
        remote_hashes = remote_hashes or {}
        for name, size in b["files"].items():
            sizes = index.get(name)
            if not sizes:
                missing.append(name)
                continue
            if size not in sizes:
                wrong.append(name)
                continue
            if local_hashes is not None:
                want = (local_hashes.get(name) or "").lower()
                got = [h.lower() for h in remote_hashes.get(name, [])]
                if not want or not got:
                    hash_missing.append(name)
                elif want not in got:
                    hash_wrong.append(name)
            present += 1
            pbytes += size
            if len(sizes) > 1:
                dups[name] = len(sizes)
        ok = (
            bool(b["files"])
            and present == len(b["files"])
            and not wrong
            and not hash_wrong
            and not hash_missing
        )
        return {
            "ok": ok,
            "missing": missing,
            "wrong": wrong,
            "hash_wrong": hash_wrong,
            "hash_missing": hash_missing,
            "dups": dups,
            "present": present,
            "present_bytes": pbytes,
        }

    def write_report(self, b: dict, statuses: dict[str, str]) -> None:
        """Append one CSV row per file so the queue leaves a paper trail."""
        if not self.report_path:
            return
        self.report_path.parent.mkdir(parents=True, exist_ok=True)
        new = not self.report_path.exists()
        with open(self.report_path, "a", newline="", encoding="utf-8") as fh:
            writer = csv.writer(fh)
            if new:
                writer.writerow(["batch", "file", "bytes", "status", "md5", "verified_at", "drive_folder"])
            stamp = now_iso()
            for name, size in b["files"].items():
                writer.writerow(
                    [
                        b["name"],
                        name,
                        size,
                        statuses.get(name, "pending"),
                        b.get("local_hashes", {}).get(name, ""),
                        stamp,
                        self.dest_url,
                    ]
                )

    def reconcile(self) -> None:
        index, count, total = self.remote_index()
        with self.lock:
            self.remote_count = count
            self.remote_bytes = total
        for b in self.batches:
            if b["status"] == "uploading" or not b["local_ok"]:
                continue
            res = self._check(b, index)
            with self.lock:
                b["present"] = res["present"]
                b["present_bytes"] = res["present_bytes"]
                b["dups"] = len(res["dups"])
                if res["ok"]:
                    if b["status"] != "verified":
                        b["status"] = "verified"
                        b["verified_at"] = b.get("verified_at") or now_iso()
                    b["msg"] = (
                        f"{len(res['dups'])} duplicate name(s) on Drive" if res["dups"] else ""
                    )
                else:
                    if b["status"] == "verified":
                        b["status"] = "pending"
                        b["verified_at"] = None
                    total = len(b["files"])
                    bits = []
                    if res["present"]:
                        bits.append(f"{res['present']} of {total} files already on Drive")
                    if res["wrong"]:
                        bits.append(f"{len(res['wrong'])} size mismatch")
                    # A batch with nothing on Drive yet is simply queued: no
                    # scary "missing" wording before the upload even starts.
                    b["msg"] = " · ".join(bits)
        self.save_state()

    # ------------------------------------------------------------- uploading
    def dest_for(self, b: dict) -> str:
        return self.dest_root()  # flat: files land directly in Videos, never in a batch folder

    def upload_cmd(self, b: dict) -> list[str]:
        src_dir = str(b.get("staging_dir") or b["dir"])
        retry_list = str(b.get("retry_list_file") or "").strip()
        list_file = retry_list or str(b.get("list_file") or "").strip()
        file_count = len(b.get("retry_files") or b.get("files") or {})
        use_no_traverse = bool(file_count and file_count < 50 and self.remote_count > 200)
        cmd = [
            self.rclone,
            "copy",
            src_dir,
            self.dest_for(b),
            "--config",
            str(RCONF),
            *self._rclone_drive_args(),
            "--exclude",
            "._*",
            "--exclude",
            ".DS_Store",
            "--exclude",
            "_manifest.csv",
            "--exclude",
            "_README_upload.md",
            "--exclude",
            "_undo_batches.sh",
            "--transfers",
            str(self.cfg["transfers"]),
            "--checkers",
            str(self.cfg["checkers"]),
            "--drive-chunk-size",
            str(self.cfg["chunk_size"]),
            "--no-traverse" if use_no_traverse else "--fast-list",
            "--drive-pacer-min-sleep",
            "10ms",
            "--drive-pacer-burst",
            "200",
            "--stats",
            "2s",
            "--stats-log-level",
            "NOTICE",
            "--use-json-log",
            "--verbose",
            "--retries",
            "5",
            "--low-level-retries",
            "20",
            "--retries-sleep",
            "5s",
        ]
        if list_file:
            cmd.extend(["--files-from", list_file])
        if self.cfg.get("skip_junk"):
            for pat in JUNK_EXCLUDES:
                cmd.extend(["--exclude", pat])
        bwlimit = str(self.cfg.get("bwlimit") or "").strip()
        if bwlimit:
            cmd.extend(["--bwlimit", bwlimit])
        if self.keep_structure() and not list_file:
            cmd.append("--create-empty-src-dirs")
        return cmd

    def _stop_proc(self) -> None:
        """Stop every running rclone process (parallel batches included)."""
        with self.lock:
            procs = list(self.procs)
            if self.proc is not None and self.proc not in procs:
                procs.append(self.proc)
        for p in procs:
            if p.poll() is not None:
                continue
            try:
                p.send_signal(signal.SIGINT)
            except ProcessLookupError:
                continue
            try:
                p.wait(timeout=15)
            except subprocess.TimeoutExpired:
                try:
                    p.kill()
                except ProcessLookupError:
                    pass

    def _stop_one(self, proc: subprocess.Popen) -> None:
        if proc.poll() is not None:
            return
        try:
            proc.send_signal(signal.SIGINT)
            proc.wait(timeout=15)
        except ProcessLookupError:
            pass
        except subprocess.TimeoutExpired:
            try:
                proc.kill()
            except ProcessLookupError:
                pass

    def _handle_line(self, line: str, batch: dict | None = None) -> None:
        line = line.strip()
        if not line:
            return
        obj = None
        try:
            obj = json.loads(line)
        except json.JSONDecodeError:
            pass
        if isinstance(obj, dict):
            level = str(obj.get("level") or "").lower()
            msg = str(obj.get("msg") or "")
            if level == "info" and msg.startswith("Copied"):
                objname = str(obj.get("object") or "")
                with self.lock:
                    b = batch or self.current
                    if b is not None and objname in b.get("files", {}):
                        b.setdefault("done_files", set()).add(objname)
                        b.setdefault("active_files", set()).discard(objname)
                        b.setdefault("file_progress", {}).pop(objname, None)
                        if not b.get("file_progress"):
                            self.promote_active(b)
            stats = obj.get("stats")
            if isinstance(stats, dict):
                with self.lock:
                    b = batch or self.current
                    if b is not None:
                        b["done"] = int(stats.get("bytes") or 0)
                        b["speed"] = float(stats.get("speed") or 0.0)
                        eta = stats.get("eta")
                        b["eta"] = float(eta) if eta not in (None, "") else None
                        xfer = stats.get("transferring")
                        if isinstance(xfer, list):
                            fp: dict[str, dict] = {}
                            done_set = b.setdefault("done_files", set())
                            known = b.get("files", {})
                            for item in xfer:
                                if not isinstance(item, dict):
                                    continue
                                name = str(item.get("name") or "")
                                if not name or name in done_set:
                                    continue
                                if known and name not in known:
                                    continue
                                size = int(item.get("size") or known.get(name, 0) or 0)
                                sent = int(item.get("bytes") or 0)
                                raw_pct = item.get("percentage")
                                if raw_pct is not None:
                                    pct = max(0, min(100, int(raw_pct)))
                                elif size > 0:
                                    pct = max(0, min(100, int(round(100.0 * sent / size))))
                                else:
                                    pct = 0
                                fp[name] = {"pct": pct, "done": sent}
                            b["file_progress"] = fp
                            if fp:
                                b["active_files"] = set(fp.keys())
            if level in ("error", "fatal", "critical"):
                err = msg.strip()[:300]
                with self.lock:
                    self.last_error = err
                    b = batch or self.current
                    if b is not None:
                        b["last_error"] = err
                self.log("rclone: " + err)
            elif level == "notice" and ("error" in msg.lower() or "failed" in msg.lower()):
                err = msg.strip()[:300]
                with self.lock:
                    self.last_error = err
                    b = batch or self.current
                    if b is not None:
                        b["last_error"] = err
            return
        self.log(line[:200])

    def promote_active(self, b: dict) -> None:
        """Mark the next pending files as active; called with self.lock held."""
        done = b.setdefault("done_files", set())
        active = b.setdefault("active_files", set())
        pending = [n for n in sorted(b.get("files", {}))
                   if n not in done and n not in active]
        try:
            limit = max(1, int(self.cfg.get("transfers", 2)))
        except (TypeError, ValueError):
            limit = 2
        for name in pending[: max(0, limit - len(active))]:
            active.add(name)

    def _upload_once(self, b: dict) -> str:
        with self.lock:
            b["status"] = "uploading"
            b["done"] = 0
            b["speed"] = 0.0
            b["eta"] = None
            b["msg"] = ""
            b["started_at"] = time.time()
            b["done_files"] = set()
            b["active_files"] = set()
            b["file_progress"] = {}
            b["last_error"] = ""
            self.promote_active(b)
            self.current = b
            self.phase = "uploading"
            self.last_error = ""
            self.save_state()
        self.log(f"upload start: {b['name']} ({b['count']} files, {human_bytes(b['bytes'])})")

        retry_tmp: Path | None = None
        staging_tmp: Path | None = None
        web_jpeg = int(self.cfg.get("web_jpeg") or 0)
        try:
            if web_jpeg > 0:
                staging_tmp = Path(tempfile.mkdtemp(prefix="fu-webjpeg-"))
                staged_files = {}
                target_names = b.get("retry_files") or list(b["files"].keys())
                self.log(f"preparing web-sized JPEGs (max {web_jpeg}px) for {len(target_names)} file(s)…")
                for rel in target_names:
                    src_f = Path(b["dir"]) / rel
                    if src_f.is_file():
                        out_f = prepare_web_jpeg_copy(src_f, staging_tmp / rel, max_px=web_jpeg)
                        staged_files[rel] = out_f.stat().st_size
                b["staging_dir"] = str(staging_tmp)
                b["files"] = staged_files
                b["bytes"] = sum(staged_files.values())
                b["list_file"] = ""
            elif b.get("retry_files"):
                fd, tmp_name = tempfile.mkstemp(prefix="fu-retry-", suffix=".txt")
                os.close(fd)
                retry_tmp = Path(tmp_name)
                retry_tmp.write_text("\n".join(b["retry_files"]) + "\n", encoding="utf-8")
                b["retry_list_file"] = str(retry_tmp)

            try:
                proc = subprocess.Popen(
                    self.upload_cmd(b),
                    stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,
                    text=True,
                    bufsize=1,
                )
            except OSError as exc:
                with self.lock:
                    b["status"] = "error"
                    b["msg"] = str(exc)
                    self.current = None
                return "error"
            with self.lock:
                self.procs.add(proc)
                self.proc = proc

            lines: queue.Queue = queue.Queue()

            def pump() -> None:
                try:
                    assert proc.stdout is not None
                    for raw in proc.stdout:
                        lines.put(raw)
                except Exception:
                    pass
                lines.put(None)

            threading.Thread(target=pump, daemon=True).start()

            rc = None
            while True:
                if self.quit:
                    self._stop_one(proc)
                    with self.lock:
                        self.procs.discard(proc)
                        if self.current is b:
                            self.current = None
                    return "quit"
                if not self.armed:
                    self._stop_one(proc)
                    with self.lock:
                        self.procs.discard(proc)
                        b["status"] = "pending"
                        b["done"] = 0
                        b["speed"] = 0.0
                        b["eta"] = None
                        if self.current is b:
                            self.current = None
                        self.phase = "paused"
                    self.log(f"paused during {b['name']}")
                    return "paused"
                try:
                    line = lines.get(timeout=0.25)
                except queue.Empty:
                    if proc.poll() is not None:
                        rc = proc.returncode
                        break
                    continue
                if line is None:
                    rc = proc.wait()
                    break
                self._handle_line(line, b)

            with self.lock:
                self.procs.discard(proc)
                if self.proc is proc:
                    self.proc = None
                if self.current is b:
                    self.current = None
                b["speed"] = 0.0
                b["eta"] = None
                b["file_progress"] = {}
                if rc != 0:
                    b["done"] = 0
        finally:
            b.pop("retry_list_file", None)
            b.pop("staging_dir", None)
            if retry_tmp is not None:
                try:
                    retry_tmp.unlink()
                except OSError:
                    pass
            if staging_tmp is not None:
                shutil.rmtree(staging_tmp, ignore_errors=True)

        if rc != 0:
            with self.lock:
                b["status"] = "error"
                b["msg"] = b.get("last_error") or self.last_error or f"rclone exited {rc}"
            self.log(f"upload failed: {b['name']} — {b['msg']}")
            return "error"

        with self.lock:
            b["status"] = "verifying"
            b["done"] = b["bytes"]
            b["done_files"] = set(b["files"])
            b["active_files"] = set()
            self.phase = "verifying"
            self.status_msg = f"Verifying {b['count']} file(s) on Google Drive… please wait"
        self.write_status_snapshot(force=True)
        checksums = bool(self.cfg.get("verify_checksums"))
        local_hashes: dict[str, str] = {}
        if checksums:
            with self.lock:
                self.status_msg = f"Hashing {b['count']} local file(s) for MD5 verify…"
            self.write_status_snapshot(force=True)
            self.log(f"hashing {b['count']} local files for checksum verify…")
            local_hashes = self._local_hashes_for(b)
            b["local_hashes"] = local_hashes
            with self.lock:
                self.status_msg = f"Comparing {b['count']} file(s) against Google Drive…"
            self.write_status_snapshot(force=True)
            self.log("local hashes done; comparing with Drive…")
        try:
            with self.remote_lock:
                index, _, _ = self.remote_index()
                remote_hashes = dict(self.remote_hashes)
        except RcloneError as exc:
            with self.lock:
                b["status"] = "error"
                b["msg"] = f"verify failed: {exc}"
            self.write_report(b, {name: "failed" for name in b["files"]})
            return "error"

        res = self._check(
            b,
            index,
            remote_hashes=remote_hashes if checksums else None,
            local_hashes=local_hashes if checksums else None,
        )
        with self.lock:
            b["present"] = res["present"]
            b["present_bytes"] = res["present_bytes"]
            b["dups"] = len(res["dups"])
            if res["ok"]:
                b["status"] = "verified"
                b["done_files"] = set(b["files"])
                b["active_files"] = set()
                b["verified_at"] = now_iso()
                b["msg"] = (
                    f"{len(res['dups'])} duplicate name(s) on Drive" if res["dups"] else ""
                )
            else:
                b["status"] = "error"
                bits = [
                    f"{len(res['missing'])} missing",
                    f"{len(res['wrong'])} size mismatch",
                ]
                if res["hash_wrong"]:
                    bits.append(f"{len(res['hash_wrong'])} checksum mismatch")
                if res["hash_missing"]:
                    bits.append(f"{len(res['hash_missing'])} checksum missing")
                b["msg"] = ", ".join(bits) + " after upload"
        failed = set(res["missing"]) | set(res["wrong"]) | set(res["hash_wrong"]) | set(res["hash_missing"])
        statuses = {name: ("failed" if name in failed else "verified") for name in b["files"]}
        self.write_report(b, statuses)
        self.save_state()
        if res["ok"]:
            b.pop("retry_files", None)
            with self.public_lock:
                self.ensure_public_viewer(force=False)
            self.log(f"verified: {b['name']} ({res['present']}/{len(b['files'])})")
            return "verified"
        b["retry_files"] = sorted(failed)
        self.log(f"verify mismatch: {b['name']} — {b['msg']}")
        return "error"

    def wait_while(self, seconds: float) -> bool:
        end = time.time() + seconds
        while time.time() < end and not self.quit:
            with self.cv:
                if not self.armed:
                    return False
                self.cv.wait(0.2)
        return not self.quit

    def process_batch(self, b: dict) -> None:
        while not self.quit:
            with self.lock:
                if not self.armed:
                    return
                if self.pause_requested:
                    self.armed = False
                    self.phase = "paused"
                    self.status_msg = "paused after the current batch"
                    self.cv.notify_all()
                    return
            result = self._upload_once(b)
            if result in ("verified", "paused", "quit"):
                if result == "verified" and (self.manual_single or not self.auto):
                    with self.lock:
                        self.armed = False
                        self.manual_single = False
                if result == "verified" and self.pause_requested:
                    with self.lock:
                        self.armed = False
                        self.phase = "paused"
                        self.status_msg = "paused after the current batch"
                        self.cv.notify_all()
                        self.log("pause requested — stopped after this batch")
                return
            with self.lock:
                b["retries"] += 1
                retries = b["retries"]
                if retries > int(self.cfg.get("max_retries", 6)):
                    self.armed = False
                    self.phase = "error"
                    self.worker_failed = True
                    self.status_msg = f"giving up on {b['name']}"
                    self.log(f"giving up on {b['name']} after {retries - 1} retries")
                    self.cv.notify_all()
                    return
                delay = min(15 * (2 ** (retries - 1)), 120)
            self.log(f"retry {retries} for {b['name']} in {delay}s")
            if not self.wait_while(delay):
                return

    def next_batch(self):
        with self.lock:
            for b in self.batches:
                if (
                    b["status"] == "pending"
                    and b["local_ok"]
                    and not b.get("_claimed")
                ):
                    b["_claimed"] = True
                    return b
        return None

    def _all_verified(self) -> bool:
        return bool(self.batches) and all(
            b["status"] == "verified" for b in self.batches
        )

    def _any_active(self) -> bool:
        return any(
            b["status"] in ("uploading", "verifying", "retrying")
            for b in self.batches
        )

    def batch_worker_loop(self) -> None:
        """Claim one batch at a time; N of these loops run in parallel."""
        while not self.quit:
            with self.lock:
                if self.pause_requested and self.armed:
                    self.armed = False
                    self.phase = "paused"
                    self.status_msg = "paused after the current batch"
                    self.log("pause requested — no new batches will start")
                    self.cv.notify_all()
                if not self.armed:
                    self.cv.wait(0.4)
                    continue
            b = self.next_batch()
            if b is None:
                with self.cv:
                    self.cv.wait(0.4)
                continue
            try:
                self.process_batch(b)
            except Exception as exc:  # a worker must never die silently
                with self.lock:
                    b["status"] = "error"
                    b["msg"] = f"{type(exc).__name__}: {exc}"
                    self.worker_failed = True
                    self.armed = False
                    self.phase = "error"
                    self.log(f"worker error on {b['name']}: {exc}")
            finally:
                with self.lock:
                    b["_claimed"] = False
                    if self.pause_requested:
                        self.armed = False
                        self.phase = "paused"
                        self.status_msg = "paused after the current batch"
                    self.cv.notify_all()

    # --------------------------------------------------------------- startup
    def startup(self) -> None:
        root = Path(self.cfg["source_root"])
        notified = False
        while not self.quit and not root.is_dir():
            with self.lock:
                self.phase = "waiting"
                self.status_msg = "External SSD not mounted — waiting for it…"
            if not notified:
                self.log(f"waiting for source: {root}")
                notified = True
            time.sleep(2)

        if self.quit:
            return
        with self.lock:
            self.phase = "scanning"
            self.status_msg = "Checking local batches…"
        self.discover()
        # A run interrupted by a crash/SIGTERM leaves batches in "error"; a
        # fresh start must retry them, not silently skip them forever.
        with self.lock:
            for b in self.batches:
                if b["status"] == "error" and b.get("local_ok", True):
                    b["status"] = "pending"
                    b["retries"] = 0
                    b["done"] = 0
                    b["msg"] = ""
                    b["started_at"] = None

        with self.lock:
            self.phase = "connecting"
            self.status_msg = "Checking Google Drive…"
        self.reconcile()
        self._resolve_dest_url()
        with self.lock:
            self.phase = "ready"
            self.status_msg = ""
            self.ready = True
        self.log(
            f"ready: {len(self.batches)} batches · {self.total_clips()} files · "
            f"{human_bytes(self.total_bytes())} · Drive has {self.remote_count} files"
        )
        self.write_status_snapshot()

    def _resolve_dest_url(self) -> None:
        fid = self._root_folder_id()
        if fid:
            self.dest_id = fid
            self.dest_url = f"https://drive.google.com/drive/folders/{fid}"
            return
        try:
            path = self.cfg["remote_path"].strip("/")
            parent, leaf = path.rsplit("/", 1) if "/" in path else ("", path)
            spec = f"{self.cfg['remote']}:" + (parent if parent else "")
            cmd = [
                self.rclone,
                "lsjson",
                spec,
                "--config",
                str(RCONF),
                "--dirs-only",
                "--no-mimetype",
                "--no-modtime",
                "--fast-list",
            ]
            res = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
            if res.returncode != 0:
                return
            for entry in json.loads(res.stdout or "[]"):
                if entry.get("Name") == leaf:
                    self.dest_id = str(entry.get("ID") or "")
                    self.dest_url = f"https://drive.google.com/drive/folders/{self.dest_id}"
                    return
        except Exception:
            pass

    def _drive_token(self) -> str:
        """Refresh an OAuth access token from rclone.conf (personal client)."""
        cp = configparser.ConfigParser()
        cp.read(RCONF)
        conf = cp[self.cfg.get("remote") or "gdrive"]
        token = json.loads(conf["token"])
        data = urllib.parse.urlencode(
            {
                "client_id": conf["client_id"],
                "client_secret": conf["client_secret"],
                "refresh_token": token["refresh_token"],
                "grant_type": "refresh_token",
            }
        ).encode()
        req = urllib.request.Request("https://oauth2.googleapis.com/token", data=data)
        with urllib.request.urlopen(req, timeout=30) as resp:
            return str(json.load(resp)["access_token"])

    def _drive_api_get(self, path_and_query: str, token: str) -> dict:
        req = urllib.request.Request(
            f"https://www.googleapis.com/drive/v3/{path_and_query}",
            headers={"Authorization": "Bearer " + token},
        )
        with urllib.request.urlopen(req, timeout=20) as resp:
            return json.load(resp)

    def resolve_folder_id(self, folder_id: str, token: str | None = None, cache: dict | None = None) -> dict:
        """Resolve a Drive folder ID to its My Drive path (or mark shared if outside My Drive)."""
        tok = token or self._drive_token()
        meta_cache = cache if cache is not None else {}

        def fetch(fid: str) -> dict:
            if fid not in meta_cache:
                meta_cache[fid] = self._drive_api_get(
                    f"files/{urllib.parse.quote(fid)}?fields=id,name,parents,mimeType&supportsAllDrives=true",
                    tok,
                )
            return meta_cache[fid]

        root_id = meta_cache.get("__root__")
        if not root_id:
            root_id = self._drive_api_get("files/root?fields=id", tok).get("id", "")
            meta_cache["__root__"] = root_id

        parts: list[str] = []
        cur = folder_id
        seen: set[str] = set()
        shared = False
        leaf_name = ""
        while cur and cur != root_id and cur not in seen:
            seen.add(cur)
            info = fetch(cur)
            name = str(info.get("name") or "")
            if not leaf_name:
                leaf_name = name
            parts.append(name)
            parents = info.get("parents") or []
            if not parents:
                shared = True
                break
            cur = str(parents[0])
        parts.reverse()
        path = "" if shared else "/".join(parts)
        return {"id": folder_id, "name": leaf_name, "path": path, "shared": shared}

    def search_drive_folders(self, query: str, limit: int = 25) -> list[dict]:
        """Search all Google Drive folders matching query and return resolved paths."""
        q_clean = (query or "").strip().replace("\\", "\\\\").replace("'", "\\'")
        if not q_clean:
            return []
        tok = self._drive_token()
        raw_q = f"mimeType='application/vnd.google-apps.folder' and trashed=false and name contains '{q_clean}'"
        params = urllib.parse.urlencode(
            {
                "q": raw_q,
                "fields": "files(id,name,parents)",
                "pageSize": str(max(1, min(50, limit))),
                "orderBy": "modifiedTime desc",
                "supportsAllDrives": "true",
                "includeItemsFromAllDrives": "true",
            }
        )
        data = self._drive_api_get(f"files?{params}", tok)
        cache: dict = {}
        results: list[dict] = []
        for item in data.get("files") or []:
            fid = str(item.get("id") or "")
            if not fid:
                continue
            cache[fid] = item
            try:
                res = self.resolve_folder_id(fid, token=tok, cache=cache)
                results.append(res)
            except Exception:
                results.append({"id": fid, "name": str(item.get("name") or ""), "path": "", "shared": True})
        return results

    def ensure_public_viewer(self, force: bool = False) -> bool:
        """Make the destination folder viewable by anyone with the link.

        This is what makes Google Drive generate folder previews for newly
        uploaded images.  It changes permissions only, never file contents.
        """
        if not bool(self.cfg.get("public_viewer", True)):
            return False
        if self.public_ensured and not force:
            return True
        if not str(self.cfg.get("remote") or "").startswith("gdrive"):
            return False
        if not self.dest_id:
            self._resolve_dest_url()
        if not self.dest_id:
            return False
        try:
            token = self._drive_token()
            base = f"https://www.googleapis.com/drive/v3/files/{self.dest_id}"
            headers = {"Authorization": "Bearer " + token}
            req = urllib.request.Request(
                base + "/permissions?supportsAllDrives=true&fields=permissions(id,type,role)",
                headers=headers,
            )
            with urllib.request.urlopen(req, timeout=30) as resp:
                perms = json.load(resp).get("permissions", [])
            for perm in perms:
                if perm.get("type") == "anyone" and perm.get("role") == "reader":
                    self.public_ensured = True
                    return True
            body = json.dumps(
                {"type": "anyone", "role": "reader", "allowFileDiscovery": False}
            ).encode()
            req = urllib.request.Request(
                base + "/permissions?supportsAllDrives=true",
                data=body,
                headers={**headers, "Content-Type": "application/json"},
                method="POST",
            )
            urllib.request.urlopen(req, timeout=30).read()
            self.public_ensured = True
            self.log("Drive destination is public (anyone with link — viewer)")
            return True
        except Exception as exc:
            self.log(f"could not set public viewer on destination: {exc}")
            return False

    @staticmethod
    def _is_auth_error(msg: str) -> bool:
        low = msg.lower()
        return any(
            pat in low
            for pat in (
                "invalid_grant",
                "token expired",
                "couldn't fetch token",
                "401 unauthorized",
                "failed to configure",
            )
        )

    # ------------------------------------------------------------------ loop
    def worker_main(self) -> None:
        startup_tries = 0
        max_startup = max(0, int(self.cfg.get("max_retries", 6)))
        while not self.quit:
            try:
                self.startup()
                break
            except Exception as exc:  # keep retrying transient errors, fail fast on auth
                err_text = str(exc)
                self.log(f"startup error: {err_text}")
                if self._is_auth_error(err_text):
                    with self.lock:
                        self.phase = "error"
                        self.status_msg = "Google Drive login expired — run Re-auth.command"
                        self.worker_failed = True
                        self.armed = False
                        self.cv.notify_all()
                    return
                startup_tries += 1
                if startup_tries > max_startup:
                    with self.lock:
                        self.phase = "error"
                        self.status_msg = f"startup failed after {max_startup} retries: {err_text}"
                        self.worker_failed = True
                        self.armed = False
                        self.cv.notify_all()
                    return
                with self.lock:
                    self.phase = "retrying"
                    self.status_msg = f"{type(exc).__name__}: {err_text} — retrying in 15s ({startup_tries}/{max_startup})"
                if not self.wait_while(15):
                    return

        if self.quit:
            return
        try:
            count = max(1, min(4, int(self.cfg.get("batch_workers", 1))))
        except (TypeError, ValueError):
            count = 1
        workers = [
            threading.Thread(target=self.batch_worker_loop, daemon=True,
                             name=f"batch-worker-{i + 1}")
            for i in range(count)
        ]
        for t in workers:
            t.start()

        try:
            while not self.quit:
                with self.lock:
                    verify = self.force_verify
                    self.force_verify = False
                if verify:
                    try:
                        with self.remote_lock:
                            self.reconcile()
                        self.log("Drive re-checked")
                    except Exception as exc:
                        self.log(f"re-check failed: {exc}")
                    continue

                with self.lock:
                    active = self._any_active()
                    all_verified = self._all_verified()
                    failed = self.worker_failed or any(
                        b["status"] in ("error", "local_error") for b in self.batches
                    )
                    any_pending = any(
                        b["status"] == "pending" and b["local_ok"]
                        for b in self.batches
                    )
                if not active and all_verified:
                    with self.lock:
                        if self.phase != "done":
                            self.phase = "done"
                            self.status_msg = "All batches uploaded and verified on Drive — safe to close"
                            self.log("ALL DONE — every clip is verified on Drive")
                            self._mark_wizard_history_verified()
                            self._celebrate()
                        self.armed = False
                        self.cv.notify_all()
                    break
                if not active and failed and not any_pending:
                    with self.lock:
                        self.phase = "error"
                        self.status_msg = "some batches need attention"
                        self.cv.notify_all()
                    break
                with self.cv:
                    self.cv.wait(0.4)
        finally:
            if self.quit:
                self._stop_proc()
            for t in workers:
                t.join(timeout=2)

    def _mark_wizard_history_verified(self) -> None:
        wpath = BASE / "wizard_state.json"
        wstate = load_json(wpath, None)
        if not isinstance(wstate, dict):
            return
        src = str(self.cfg.get("source_root") or "")
        rpath = str(self.cfg.get("remote_path") or "")
        changed = False
        for entry in reversed(wstate.get("history") or []):
            if isinstance(entry, dict) and entry.get("source") == src and entry.get("remote_path") == rpath:
                entry["verified"] = True
                if self.dest_url:
                    entry["dest_url"] = self.dest_url
                changed = True
                break
        if changed:
            tmp = wpath.with_suffix(".json.tmp")
            try:
                tmp.write_text(json.dumps(wstate, indent=2) + "\n", encoding="utf-8")
                os.replace(tmp, wpath)
            except OSError:
                pass

    def _celebrate(self) -> None:
        try:
            subprocess.Popen(
                ["afplay", "/System/Library/Sounds/Glass.aiff"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        except Exception:
            pass

    # ------------------------------------------------------------- UI shared
    def overall(self):
        done = 0
        speed = 0.0
        for b in self.batches:
            if b["status"] in ("verified", "verifying"):
                done += b["bytes"]
            else:
                base = int(b.get("present_bytes", 0) or 0)
                live = int(b.get("done", 0) or 0) if b["status"] == "uploading" else 0
                done += min(b["bytes"], base + live)
            if b["status"] == "uploading":
                speed += float(b.get("speed", 0.0) or 0.0)
        total = self.total_bytes()
        eta = None
        if speed > 0 and total > done:
            eta = (total - done) / speed
        return done, total, speed, eta

    def batch_progress(self, b: dict):
        if b["status"] == "verified":
            return b["bytes"], 100.0
        if b["status"] == "uploading":
            prog = min(b["bytes"], b["present_bytes"] + b["done"])
            pct = 100.0 * prog / b["bytes"] if b["bytes"] else 0.0
            return prog, pct
        return min(b["bytes"], b["present_bytes"]), (
            100.0 * min(b["bytes"], b["present_bytes"]) / b["bytes"] if b["bytes"] else 0.0
        )

    # ------------------------------------------------------------------- TUI
    def handle_key(self, ch: int) -> None:
        if ch in (-1, curses.KEY_RESIZE):
            return
        try:
            key = chr(ch)
        except ValueError:
            return
        if key == "q":
            self.quit = True
            with self.cv:
                self.cv.notify_all()
            self.log("quit requested")
        elif key == " ":
            with self.cv:
                if self.armed:
                    self.armed = False
                    self.log("paused")
                else:
                    self.armed = True
                    self.manual_single = False
                    self.log("started")
                self.cv.notify_all()
        elif key == "a":
            with self.lock:
                self.auto = not self.auto
                self.log(f"auto-advance {'ON' if self.auto else 'OFF'}")
        elif key == "n":
            with self.cv:
                self.armed = True
                self.manual_single = True
                self.log("next batch requested")
                self.cv.notify_all()
        elif key == "v":
            with self.lock:
                self.force_verify = True
                self.log("re-check requested")
            with self.cv:
                self.cv.notify_all()
        elif key == "r":
            with self.cv:
                for b in self.batches:
                    if b["status"] == "error":
                        b["status"] = "pending"
                        b["retries"] = 0
                self.armed = True
                self.phase = "ready"
                self.log("failed batches reset")
                self.cv.notify_all()
        elif key == "o":
            if self.dest_url:
                subprocess.Popen(
                    ["open", self.dest_url],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
                self.log("opened Drive folder")
            else:
                self.log("Drive folder URL not resolved yet")

    def _attr(self, name: str, bold: bool = False) -> int:
        if curses is None or not curses.has_colors():
            return curses.A_BOLD if bold else 0
        try:
            pair = curses.color_pair({"green": 1, "yellow": 2, "red": 3, "cyan": 4, "magenta": 5}[name])
        except Exception:
            pair = 0
        return pair | (curses.A_BOLD if bold else 0)

    def phase_label(self) -> str:
        if self.phase == "done":
            return "DONE"
        if self.phase == "error":
            return "ERROR"
        if not self.armed and self.phase not in ("starting", "waiting", "connecting", "retrying"):
            return "PAUSED"
        return self.phase.upper()

    def draw(self, stdscr) -> None:
        if curses is None:
            return
        h, w = stdscr.getmaxyx()
        stdscr.erase()
        compact = h < 26 or w < 96

        def put(y: int, text: str, attr: int = 0) -> None:
            if 0 <= y < h and w > 2:
                try:
                    stdscr.addnstr(y, 0, text, max(0, w - 1), attr)
                except curses.error:
                    pass

        def bar(pct: float, width: int) -> str:
            pct = max(0.0, min(100.0, pct))
            filled = int(round(width * pct / 100.0))
            return "█" * filled + "░" * (width - filled)

        done, total, speed, eta = self.overall()
        local_counts = sum(1 for b in self.batches if b["local_ok"])
        title = " FOOTAGE UPLOADER  →  GOOGLE DRIVE "
        put(0, title, self._attr("cyan", True))

        y = 1
        if not compact:
            put(
                y,
                f" Drive : {self.cfg['remote_path']}   (flat — files go straight into this folder)",
                self._attr("cyan"),
            )
            y += 1
        put(
            y,
            f" Local : {local_counts}/{len(self.batches)} batches · {self.total_clips():,} files · "
            f"{human_bytes(self.total_bytes())}    Drive now: {self.remote_count:,} files · "
            f"{human_bytes(self.remote_bytes)}",
            self._attr("green") if self.local_ok else self._attr("red"),
        )
        y += 1
        put(
            y,
            f" State : {self.phase_label():<8}  auto-advance: {'ON' if self.auto else 'OFF'}   "
            f"transfers: {self.cfg['transfers']}   "
            f"{self.status_msg}",
            self._attr("green") if self.phase == "done" else self._attr("yellow"),
        )
        y += 2

        header = "   #  BATCH                        CLIPS       SIZE  STATUS        PROGRESS"
        put(y, header, self._attr("cyan", True))
        y += 1
        for b in self.batches:
            prog, pct = self.batch_progress(b)
            status = b["status"]
            if status == "verified":
                st, attr = "uploaded ✓", self._attr("green")
            elif status == "uploading":
                st, attr = "uploading ↑", self._attr("cyan")
            elif status == "verifying":
                st, attr = "checking …", self._attr("magenta")
            elif status == "error":
                st, attr = "error ✗", self._attr("red")
            elif status == "local_error":
                st, attr = "local mismatch", self._attr("red")
            elif status == "pending":
                st, attr = ("paused" if not self.armed else "queued"), self._attr("yellow")
            else:
                st, attr = status, 0

            if status in ("uploading", "verifying"):
                tail = (
                    f"{pct:3.0f}% {human_bytes(prog)}/{human_bytes(b['bytes'])} "
                    f"{human_speed(b['speed'])} ETA {human_eta(b['eta'])}"
                )
            elif status == "verified":
                tail = f"{b['count']} files ok" + (
                    f" · {b['dups']} dup" if b.get("dups") else ""
                )
            elif status == "local_error":
                tail = b["msg"]
            elif status == "error":
                tail = b["msg"][:42]
            else:
                tail = f"{b['count']} files" + (
                    f" · {b['present']} on Drive" if b.get("present") else ""
                )

            row = (
                f"  {b['idx']:02d}  {b['name'][:27]:<27} {b['count']:>5}  "
                f"{human_bytes(b['bytes']):>9}  {st:<13} {tail}"
            )
            put(y, row, attr)
            y += 1
            if y >= h - 5:
                break

        y += 1
        bar_w = max(12, min(38, w - 62))
        line = (
            f"  OVERALL  {bar(100.0 * done / total if total else 0, bar_w)}  "
            f"{sum(1 for b in self.batches if b['status'] == 'verified')}/{len(self.batches)} batches  "
            f"{human_bytes(done)} / {human_bytes(total)}  {human_speed(speed)}  ETA {human_eta(eta)}"
        )
        put(y, line, self._attr("cyan", True))
        y += 1

        logs = list(self.logs)
        for msg in logs[-(2 if compact else 3):]:
            put(y, "  " + msg, self._attr("yellow"))
            y += 1

        if not compact:
            y = max(y, h - 3)
        else:
            y = max(y, h - 2)
        keyline = (
            "  [space] start/pause   [a] auto   [n] next   [v] re-check   "
            "[r] retry failed   [o] open Drive   [q] quit"
        )
        put(h - 2, keyline, self._attr("cyan"))
        if self.phase == "done":
            put(
                h - 1,
                f"  ✓ all {self.total_clips():,} files ({human_bytes(self.total_bytes())}) verified on Drive",
                self._attr("green", True),
            )
        else:
            put(h - 1, "", 0)
        try:
            stdscr.refresh()
        except curses.error:
            pass

    def run_tui(self) -> int:
        if curses is None:
            return self.run_headless()
        self.worker = threading.Thread(target=self.worker_main, daemon=True)
        self.worker.start()

        def loop(stdscr) -> None:
            try:
                curses.curs_set(0)
            except curses.error:
                pass
            stdscr.nodelay(True)
            stdscr.timeout(150)
            try:
                curses.start_color()
                curses.use_default_colors()
                curses.init_pair(1, curses.COLOR_GREEN, -1)
                curses.init_pair(2, curses.COLOR_YELLOW, -1)
                curses.init_pair(3, curses.COLOR_RED, -1)
                curses.init_pair(4, curses.COLOR_CYAN, -1)
                curses.init_pair(5, curses.COLOR_MAGENTA, -1)
            except curses.error:
                pass
            while not self.quit:
                ch = stdscr.getch()
                if ch != -1:
                    self.handle_key(ch)
                self.draw(stdscr)
            try:
                curses.curs_set(1)
            except curses.error:
                pass

        try:
            curses.wrapper(loop)
        except KeyboardInterrupt:
            self.quit = True
        finally:
            self.shutdown()
        return 0

    def shutdown(self) -> None:
        self.quit = True
        with self.cv:
            self.cv.notify_all()
        self._stop_proc()
        self.save_state()
        self.write_status_snapshot()

    # -------------------------------------------------------------- snapshot
    def _file_rows(self, b: dict) -> list[dict]:
        done = b.get("done_files", set())
        active = b.get("active_files", set()) if b.get("status") == "uploading" else set()
        fp = b.get("file_progress") or {}
        rows = []
        for name in sorted(b.get("files", {})):
            size = b["files"][name]
            if b.get("status") in ("verified", "verifying") or name in done:
                st, pct, sent = "done", 100, size
            elif name in active or name in fp:
                info = fp.get(name) or {}
                st = "uploading"
                pct = int(info.get("pct") or 0)
                sent = int(info.get("done") or 0)
            else:
                st, pct, sent = "pending", 0, 0
            rows.append({"name": name, "bytes": size, "status": st, "pct": pct, "done": sent})
        return rows

    def status_snapshot(self) -> dict:
        with self.lock:
            batches = []
            for b in self.batches:
                batches.append(
                    {
                        "idx": b["idx"],
                        "name": b["name"],
                        "dir": str(b["dir"]),
                        "count": b["count"],
                        "bytes": b["bytes"],
                        "status": b["status"],
                        "done": b.get("done", 0),
                        "speed": b.get("speed", 0.0),
                        "eta": b.get("eta"),
                        "present": b.get("present", 0),
                        "msg": b.get("msg", ""),
                        "files": self._file_rows(b),
                    }
                )
            done, _, speed, _ = self.overall()
            done_files = 0
            for b in self.batches:
                if b["status"] == "verified":
                    done_files += b["count"]
                else:
                    done_files += max(int(b.get("present", 0) or 0), len(b.get("done_files", ())))
            elapsed = max(1.0, time.time() - self._run_started_at)
            fps = round(done_files / elapsed, 2) if done_files else 0.0
            return {
                "updated": now_iso(),
                "phase": self.phase,
                "phase_label": self.phase_label(),
                "status_msg": self.status_msg,
                "source_root": self.cfg.get("source_root", ""),
                "remote": self.dest_root(),
                "dest_url": self.dest_url,
                "overall": {
                    "files": self.total_clips(),
                    "done_files": done_files,
                    "files_per_sec": fps,
                    "bytes": self.total_bytes(),
                    "done": done,
                    "speed": speed,
                },
                "batches": batches,
            }

    def write_status_snapshot(self, force: bool = False) -> None:
        if not self.status_path:
            return
        snap = self.status_snapshot()
        sig = (
            snap["phase"],
            snap["status_msg"],
            snap["dest_url"],
            snap["overall"]["done"],
            snap["overall"]["done_files"],
            int(snap["overall"]["speed"]),
            tuple(
                (
                    b["name"],
                    b["status"],
                    b["done"],
                    b["present"],
                    b["msg"],
                    tuple((f["name"], f["pct"]) for f in b["files"] if f["status"] == "uploading"),
                )
                for b in snap["batches"]
            ),
        )
        if not force and sig == self._last_snap_sig:
            return
        self._last_snap_sig = sig
        try:
            self.status_path.parent.mkdir(parents=True, exist_ok=True)
            tmp = self.status_path.with_suffix(self.status_path.suffix + ".tmp")
            with open(tmp, "w", encoding="utf-8") as fh:
                json.dump(snap, fh)
            os.replace(tmp, self.status_path)
        except OSError:
            pass

    # -------------------------------------------------------------- headless
    def run_headless(self) -> int:
        self.worker = threading.Thread(target=self.worker_main, daemon=True)
        self.worker.start()
        last = 0.0
        last_snap = 0.0
        try:
            while not self.quit:
                time.sleep(0.5)
                if time.time() - last_snap >= 1:
                    last_snap = time.time()
                    self.write_status_snapshot()
                with self.lock:
                    terminal = self.phase in ("done", "error") and not self._any_active()
                    term_phase = self.phase
                    term_msg = self.status_msg
                    bad_batches = [
                        (b["name"], b.get("msg") or b["status"])
                        for b in self.batches
                        if b["status"] in ("error", "local_error")
                    ]
                if terminal:
                    if term_phase == "error":
                        if term_msg:
                            print(f"[{time.strftime('%H:%M:%S')}] ERROR     {term_msg}", flush=True)
                        for bname, bmsg in bad_batches:
                            print(f"[{time.strftime('%H:%M:%S')}] ERROR     {bname}: {bmsg}", flush=True)
                    break
                if time.time() - last < 5:
                    continue
                last = time.time()
                done, total, speed, eta = self.overall()
                with self.lock:
                    active = [b["name"] for b in self.batches
                              if b["status"] in ("uploading", "verifying")]
                    detail = ", ".join(active)[:60]
                    if not detail and self.status_msg:
                        detail = self.status_msg[:120]
                    print(
                        f"[{time.strftime('%H:%M:%S')}] {self.phase_label():<9} "
                        f"{done / 1e9:6.2f}/{total / 1e9:6.2f} GB "
                        f"{human_speed(speed):>10} ETA {human_eta(eta):<7} "
                        f"{detail}",
                        flush=True,
                    )
        except KeyboardInterrupt:
            self.log("interrupted")
        finally:
            self.shutdown()
        return 0 if self._all_verified() else 1

    # ----------------------------------------------------------------- dedupe
    def dedupe_cmd(self, apply: bool = False) -> list[str]:
        cmd = [
            self.rclone,
            "dedupe",
            self.dest_root(),
            "--config",
            str(RCONF),
            "--dedupe-mode",
            "newest",
            "-v",
        ]
        if not apply:
            cmd.append("--dry-run")
        return cmd

    def run_dedupe(self, apply: bool = False) -> int:
        mode = "Applying" if apply else "Dry-run preview"
        print(f"{mode}: rclone dedupe ({self.dest_root()})…", flush=True)
        res = subprocess.run(self.dedupe_cmd(apply=apply), capture_output=True, text=True, timeout=600)
        out = (res.stdout or "") + (res.stderr or "")
        if out.strip():
            print(out.strip(), flush=True)
        return res.returncode

    # ------------------------------------------------------------------ watch
    def _scan_watch_candidates(self, root: Path) -> dict[str, int]:
        found: dict[str, int] = {}
        for f in sorted(root.rglob("*")):
            if not f.is_file():
                continue
            rel = f.relative_to(root)
            if any(part.startswith(".") for part in rel.parts):
                continue
            if rel.name.startswith("._") or rel.name in SKIP_FILES:
                continue
            if self._is_junk(rel.name, rel.parts):
                continue
            try:
                found[rel.as_posix()] = f.stat().st_size
            except OSError:
                pass
        return found

    def _stable_new_files(
        self,
        current: dict[str, int],
        previous: dict[str, int],
        uploaded: dict[str, int],
    ) -> dict[str, int]:
        """Return files whose size stayed unchanged across two scans and aren't uploaded yet."""
        ready: dict[str, int] = {}
        for rel, size in current.items():
            if uploaded.get(rel) == size:
                continue
            if previous.get(rel) == size:
                ready[rel] = size
        return ready

    def run_watch(self, interval: int = 30) -> int:
        root = Path(self.cfg["source_root"])
        if not root.is_dir():
            print(f"source folder not found: {root}", flush=True)
            return 2
        interval = max(5, int(interval))
        self.phase = "watching"
        self.status_msg = f"Watching {root.name} every {interval}s…"
        self.log(self.status_msg)
        print(f"[{time.strftime('%H:%M:%S')}] WATCHING  {root} → {self.dest_root()} (every {interval}s)", flush=True)
        try:
            index, count, _ = self.remote_index()
            self.remote_count = count
            uploaded: dict[str, int] = {k: v[-1] for k, v in index.items() if v}
            self._resolve_dest_url()
        except RcloneError as exc:
            print(f"ERROR: {exc}", flush=True)
            return 2

        previous = self._scan_watch_candidates(root)
        self.write_status_snapshot(force=True)
        batch_num = 0
        try:
            while not self.quit:
                end = time.time() + interval
                while time.time() < end and not self.quit:
                    time.sleep(0.5)
                if self.quit:
                    break
                current = self._scan_watch_candidates(root)
                ready = self._stable_new_files(current, previous, uploaded)
                previous = current
                if not ready:
                    self.phase = "watching"
                    self.status_msg = f"Watching {root.name} · {len(uploaded)} file(s) on Drive"
                    self.write_status_snapshot()
                    continue
                batch_num += 1
                fd, tmp_name = tempfile.mkstemp(prefix="fu-watch-", suffix=".txt")
                os.close(fd)
                list_path = Path(tmp_name)
                try:
                    list_path.write_text("\n".join(sorted(ready)) + "\n", encoding="utf-8")
                    b = {
                        "idx": batch_num,
                        "name": f"Watch {batch_num:02d} ({len(ready)} files)",
                        "dir": root,
                        "list_file": str(list_path),
                        "files": dict(ready),
                        "count": len(ready),
                        "bytes": sum(ready.values()),
                        "status": "pending",
                        "retries": 0,
                        "done": 0,
                        "speed": 0.0,
                        "eta": None,
                        "present": 0,
                        "present_bytes": 0,
                        "dups": 0,
                        "msg": "",
                        "verified_at": None,
                        "started_at": None,
                        "local_ok": True,
                    }
                    with self.lock:
                        self.batches.append(b)
                        self.armed = True
                    print(f"[{time.strftime('%H:%M:%S')}] UPLOADING {len(ready)} new file(s) ({human_bytes(b['bytes'])})", flush=True)
                    result = self._upload_once(b)
                    if result == "verified":
                        uploaded.update(ready)
                        self.remote_count = max(self.remote_count, len(uploaded))
                        self._resolve_dest_url()
                        print(f"[{time.strftime('%H:%M:%S')}] VERIFIED  {len(ready)} file(s) on Drive", flush=True)
                    self.phase = "watching"
                    self.status_msg = f"Watching {root.name} · {len(uploaded)} file(s) on Drive"
                    self.write_status_snapshot(force=True)
                finally:
                    try:
                        list_path.unlink()
                    except OSError:
                        pass
        except KeyboardInterrupt:
            pass
        finally:
            self.shutdown()
        return 0

    # ----------------------------------------------------------------- verify
    def run_verify(self) -> int:
        print("Scanning local batches…")
        self.discover()
        print(f"  {len(self.batches)} batches · {self.total_clips():,} files · "
              f"{human_bytes(self.total_bytes())}")
        bad = [b for b in self.batches if not b["local_ok"]]
        for b in bad:
            print(f"  LOCAL MISMATCH  {b['name']}: {b['msg']}")
        if bad:
            print("  fix the local folders before uploading")
            return 2

        print("Listing Google Drive target…")
        try:
            self.reconcile()
        except RcloneError as exc:
            print(f"  cannot reach Drive: {exc}")
            return 2

        print(f"\n  target: {self.dest_root()}")
        print(f"  Drive folder now holds {self.remote_count:,} files · "
              f"{human_bytes(self.remote_bytes)}\n")
        print(f"  {'#':>2}  {'batch':<28} {'files':>5} {'size':>10}  {'on drive':>8}  status")
        ok = 0
        for b in self.batches:
            st = "verified" if b["status"] == "verified" else (b["msg"] or "pending")
            if b["status"] == "verified":
                ok += 1
            print(f"  {b['idx']:02d}  {b['name']:<28} {b['count']:>5} "
                  f"{human_bytes(b['bytes']):>10}  {b['present']:>8}  {st}")
        print(f"\n  verified {ok}/{len(self.batches)} batches · "
              f"{human_bytes(sum(b['bytes'] for b in self.batches if b['status'] == 'verified'))} "
              f"of {human_bytes(self.total_bytes())} on Drive")
        missing = [b["name"] for b in self.batches if b["status"] != "verified"]
        if missing:
            print("  still to upload: " + ", ".join(missing))
        return 0 if not missing else 1


def resolve_config(args) -> tuple[dict, Path]:
    path = Path(args.config).expanduser().resolve()
    cfg = load_config(path)
    if "source_root" not in cfg:
        raise SystemExit(f"bad config: {path}")
    return cfg, path


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Footage Uploader → Google Drive")
    parser.add_argument("--config", default=str(CONFIG_PATH))
    parser.add_argument("--headless", action="store_true", help="no TUI, plain progress log")
    parser.add_argument("--verify", action="store_true", help="check only, upload nothing")
    parser.add_argument("--reset", action="store_true", help="forget the saved upload ledger")
    parser.add_argument("--start", action="store_true", help="start uploading immediately (GUI/headless)")
    parser.add_argument("--transfers", type=int, default=None, help="simultaneous file uploads (1-16)")
    parser.add_argument("--batch-workers", type=int, default=None,
                        help="upload N batches in parallel (1-4; default from config)")
    parser.add_argument("--bwlimit", default=None, help='bandwidth cap, e.g. "20M" (empty = unlimited)')
    parser.add_argument("--report", default=None, help="directory for the per-file upload report CSV")
    parser.add_argument("--schedule", default=None, help="start at HH:MM (today or tomorrow)")
    parser.add_argument("--checksums", action="store_true", help="verify MD5 checksums, not just size")
    parser.add_argument("--clean-logs", action="store_true", help="delete upload.log and report CSVs")
    parser.add_argument("--status", default=None, help="write a JSON status snapshot for the GUI")
    parser.add_argument("--remote", default=None, help="rclone remote name (overrides config.json)")
    parser.add_argument("--batch-plan", default=None, help="zero-move plan.json generated by wizard --no-move")
    parser.add_argument("--skip-junk", action="store_true", help="skip camera/OS junk (.THM, .LRV, .xmp, Thumbs.db)")
    parser.add_argument("--web-jpeg", type=int, default=None, help="compress JPEGs via macOS sips to max_px (e.g. 2048; 0=off)")
    parser.add_argument("--preflight", action="store_true", help="verify Drive auth & free quota, then exit")
    parser.add_argument("--needed-bytes", type=int, default=0, help="required bytes for --preflight quota check")
    parser.add_argument("--dedupe", action="store_true", help="dry-run preview of Drive duplicate cleanup")
    parser.add_argument("--dedupe-apply", action="store_true", help="deduplicate Drive destination (keep newest)")
    parser.add_argument("--resolve-url", default=None, help="resolve a Google Drive folder URL or ID to JSON path")
    parser.add_argument("--search-folders", default=None, help="search Google Drive folders by name (outputs JSON)")
    parser.add_argument("--watch", type=int, nargs="?", const=30, default=None,
                        help="watch source folder and auto-upload new files every N seconds (default 30)")
    parser.add_argument(
        "--public-viewer",
        dest="public_viewer",
        action="store_true",
        default=None,
        help="make the destination folder viewable by anyone with the link (default)",
    )
    parser.add_argument(
        "--no-public-viewer",
        dest="public_viewer",
        action="store_false",
        help="keep the destination folder private",
    )
    args = parser.parse_args(argv)

    cfg, cfg_path = resolve_config(args)
    cfg = apply_cli_overrides(cfg, args)
    if args.reset:
        try:
            STATE_PATH.unlink()
            print(f"removed {STATE_PATH}")
        except FileNotFoundError:
            print("no saved state")
        return 0

    if args.clean_logs:
        removed = clean_logs(LOG_PATH, BASE / "reports")
        print(f"removed {removed} log/report file(s); resume ledger untouched")
        return 0

    if not RCONF.exists():
        print(
            "rclone.conf is missing.\n"
            "Run ./Re-auth.command (or: ./bin/rclone config reconnect gdrive: "
            f'--config "{RCONF}") and try again.'
        )
        return 2

    app = App(cfg, cfg_path)
    if args.resolve_url:
        fid = extract_drive_folder_id(args.resolve_url) or args.resolve_url.strip()
        try:
            print(json.dumps(app.resolve_folder_id(fid), ensure_ascii=False), flush=True)
            return 0
        except Exception as exc:
            print(json.dumps({"error": str(exc)}), flush=True)
            return 2
    if args.search_folders is not None:
        try:
            print(json.dumps(app.search_drive_folders(args.search_folders), ensure_ascii=False), flush=True)
            return 0
        except Exception as exc:
            print(json.dumps({"error": str(exc)}), flush=True)
            return 2
    if args.preflight:
        ok, msg, _ = preflight_drive(
            app.rclone, RCONF, str(cfg.get("remote") or "gdrive"), needed_bytes=int(args.needed_bytes or 0)
        )
        print(msg, flush=True)
        return 0 if ok else 2
    if args.dedupe or args.dedupe_apply:
        return app.run_dedupe(apply=bool(args.dedupe_apply))
    if args.verify:
        return app.run_verify()
    def _sig(_signum, _frame):
        app.quit = True
        with app.cv:
            app.cv.notify_all()
        app._stop_proc()

    signal.signal(signal.SIGINT, _sig)
    signal.signal(signal.SIGTERM, _sig)
    if args.watch is not None:
        return app.run_watch(interval=args.watch)

    def _pause(_signum, _frame):
        app.pause_requested = True
        with app.cv:
            app.cv.notify_all()
        app.log("pause requested — will stop after the current batch")

    def _resume(_signum, _frame):
        app.pause_requested = False
        with app.lock:
            app.armed = True
            if app.phase == "paused":
                app.phase = "ready"
                app.status_msg = ""
        with app.cv:
            app.cv.notify_all()
        app.log("resuming")

    if hasattr(signal, "SIGUSR1"):
        signal.signal(signal.SIGUSR1, _pause)
        signal.signal(signal.SIGUSR2, _resume)

    if cfg.get("schedule_at"):
        when = next_run_time(str(cfg["schedule_at"]))
        print(f"Waiting until {when:%Y-%m-%d %H:%M} before starting…", flush=True)
        while datetime.now() < when:
            time.sleep(10)

    return app.run_tui() if not args.headless else app.run_headless()


if __name__ == "__main__":
    sys.exit(main())
