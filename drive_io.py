"""Shared Google Drive API, OAuth token caching, and file-filter helpers.

Used by both uploader.py and wizard.py so file filters, Drive URL parsing,
quota pre-flight checks, and OAuth token refresh live in one place.
"""

from __future__ import annotations

import configparser
import json
import os
import re
import subprocess
import time
import urllib.parse
import urllib.request
from pathlib import Path

BASE = Path(__file__).resolve().parent
TOKEN_CACHE_PATH = BASE / ".token_cache.json"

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
JUNK_DIRS = {".spotlight-v100", ".fseventsd"}
JUNK_EXCLUDES = ("*.THM", "*.thm", "*.LRV", "*.lrv", "*.xmp", "*.XMP", "Thumbs.db", "desktop.ini")

DRIVE_FOLDER_URL_RE = re.compile(
    r"(?:drive\.google\.com/(?:drive/(?:u/\d+/)?folders/|open\?id=)|^id:)([A-Za-z0-9_-]{10,})"
)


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


def load_json(path: Path, default):
    try:
        with open(path, "r", encoding="utf-8") as fh:
            return json.load(fh)
    except (FileNotFoundError, json.JSONDecodeError, OSError):
        return default


def extract_drive_folder_id(raw: str) -> str | None:
    """Extract a Google Drive folder ID from a Drive URL or 'id:<ID>' spec."""
    m = DRIVE_FOLDER_URL_RE.search((raw or "").strip())
    return m.group(1) if m else None


def list_remotes(rconf: Path) -> list[str]:
    """Return all configured remote names from rclone.conf."""
    cp = configparser.ConfigParser()
    try:
        cp.read(rconf, encoding="utf-8")
    except OSError:
        return []
    return list(cp.sections())


def get_drive_token(
    rconf: Path,
    remote: str = "gdrive",
    cache_path: Path = TOKEN_CACHE_PATH,
    force_refresh: bool = False,
) -> str:
    """Return a valid OAuth access token, caching it for ~50 minutes on disk (0600)."""
    now = time.time()
    cache = load_json(cache_path, {}) if not force_refresh else {}
    if isinstance(cache, dict):
        entry = cache.get(remote)
        if isinstance(entry, dict):
            tok = str(entry.get("access_token") or "")
            exp = float(entry.get("expires_at") or 0)
            if tok and exp > now + 120:
                return tok

    cp = configparser.ConfigParser()
    cp.read(rconf, encoding="utf-8")
    conf = cp[remote]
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
        payload = json.load(resp)
    access = str(payload["access_token"])
    expires_in = int(payload.get("expires_in") or 3600)
    if not isinstance(cache, dict):
        cache = {}
    cache[remote] = {"access_token": access, "expires_at": now + max(300, expires_in - 300)}
    try:
        tmp = cache_path.with_suffix(".tmp")
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(cache, fh)
        os.replace(tmp, cache_path)
    except OSError:
        pass
    return access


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
