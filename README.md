# Mantai Halloween 2026 → Google Drive uploader

Uploads the 9 local batch folders (1,032 clips, **76.08 GB**) into:

```
My Drive / UC / 2026 / Organisasi / INFINITY / Event / Mantai Haloween 2026 / Dokum / Videos
```

**Files land flat** in `Videos` — the “Batch NN” folder name is *not* created on
Drive. Original MP4 bytes are uploaded as-is: **no compression, no re-encoding,
no renaming, no deletion** on either side.

## Quick start

1. Double-click **`Start Upload.command`** (it opens Terminal).
2. Wait for `ready` — the window opens **paused**.
3. Press **space** to start. Leave the Terminal window open while it runs
   (`caffeinate` keeps the Mac and the SSD awake).
4. When it finishes, a read-only final check prints in the same window. The
   window stays open until you press Return.

If macOS asks, allow Terminal to access the external SSD
(System Settings → Privacy & Security → Files and Folders → Terminal).

## GUI app (Footage Uploader.app)

For a window-based workflow, double-click **`Footage Uploader.app`** on the
Desktop. **Drag one or more source folders** onto the source area (or use
**Add folders…**), set the Drive destination, batch size and structure toggle,
then press **Prepare & upload all**. Each source is batched and uploaded in
turn; progress, status and the backend log update live, and the Mac stays awake
during the transfer. The last sources/destination/batch size are remembered in
`gui_state.json`.

- **Multiple sources** — drop several folders at once; they are processed one
  after another, each with its own Batch folders and history entry, into the
  same Drive destination.
- **Extended mode** (off by default) — shows a destination field under every
  source row so a specific source can be linked to a specific Drive folder.
  Use **Browse…** on the row to pick that folder visually; leave the field blank
  to use the shared destination below. The queue still uploads the sources one
  after another.
- **Simultaneous uploads** — a 1–10 stepper controls how many *files* rclone
  transfers at once (`--transfers`), independent of batching. Batching is a
  checkpoint/verification unit, not a concurrency setting. The GUI progress bar
  covers the whole queue.
- **Upload queue (text)** — the Batches table has a text list under it: one row
  per file, with a Waiting / Uploading… / Uploaded status that advances as
  rclone reports each file copied. No image previews, no thumbnail grid.
- **Parallel batches** — a 1–4 stepper (`--batch-workers`) lets several *batches*
  upload at the same time. `Simultaneous uploads` still controls files inside
  each batch, so 3 batches × 5 files can mean 15 transfers in flight. Default 1.
- **Max files per batch** — optional cap (0 = no limit) so a 150 MB batch cannot
  contain hundreds of tiny files. Passed to the planner as `--max-files`.
- **Pause / Resume** — pauses after the current batch without killing the upload
  (`SIGUSR1`), then resumes the queue (`SIGUSR2`). Stop is still immediate.
- **Plan only** — runs the wizard with `--dry-run --plan-json` for every enabled
  source and shows batch count, files, total size and free disk before anything
  is moved or uploaded.
- **Re-check Drive** — runs `uploader.py --verify` while idle, re-listing Drive
  and reconciling the ledger by name + size. Use this after a crash or a manual
  Drive change.
- **Finish actions** — when the queue succeeds you can leave the Mac alone,
  sleep it, eject the first source volume, or quit the app.
- **Enable/disable and reorder sources** — the eye button skips a source without
  removing it; the up/down arrows change the queue order. Disabled sources stay
  in the list but are not prepared, uploaded or restored automatically.
- **Restore original folders after upload** (on by default) — when the queue
  finishes, `restore.py` moves every file out of its `Batch NN` folder back to
  its original folder and removes the now-empty Batch folders. Missing files
  are skipped, the rest of the folder tree is still rebuilt, and an existing
  file is never overwritten. Turn the toggle off to keep the Batch layout, or
  press **Restore folders** to run it manually at any time (queue stopped).
- **Bandwidth limit** — type a cap such as `20M` (rclone syntax) to keep the
  connection usable during the day; leave it empty for full speed. It is passed
  as `--bwlimit`.
- **Scheduled start** — set a time (today or tomorrow, local) and the queue waits
  before preparing/uploading. The status line and menu-bar item show the wait.
- **Public viewer link + previews** — on by default: after a batch verifies,
  the uploader sets the destination folder to **Anyone with the link — Viewer**
  (not searchable in Drive). This is what makes Google Drive render folder
  thumbnails for newly uploaded images. It changes permissions only, never file
  contents. Use `--no-public-viewer` or `"public_viewer": false` in
  `config.json` to keep a destination private.
- **MD5 checksums (optional)** — after each batch the uploader hashes local files
  and compares them with Drive's MD5, on top of name + size. Slower; catches
  silent corruption.
- **Per-file report** — when enabled, every run writes
  `reports/upload-report-YYYYmmdd-HHMMSS.csv` with batch, file, bytes, status,
  MD5 (when checksums are on), timestamp and a clickable Drive folder URL.
- **Auto subfolder** — optional: append a folder named after each source to the
  destination, so several events can share one parent folder. Off by default.
- **Duplicate-filename warning** — before starting, scans all sources and refuses
  to start if two sources would write the same flat filename (or same relative
  path in structure mode); tells you exactly which two folders collide.
- **Notifications + menu bar** — a macOS notification when the queue finishes or
  fails, and a menu-bar item with live percentage/status and a Stop button.
- **Per-source progress rows** — under the overall bar, each source shows
  Queued / Preparing / Uploading / Done / Failed with its own mini progress.
- **Batches table** — the same data as the terminal view: batch number, name,
  clips, size, live status and a per-batch progress bar, refreshed from the
  uploader's `gui_status.json` snapshot once per second.
- **Browse Drive…** — lists your Drive folders (via rclone) so you can pick the
  destination visually instead of remembering the path; `Up` navigates and
  `Use this folder` fills the field.
- **New folder from the destination picker** — inside **Browse Drive…**, press
  **New folder…**, type a name, and the folder is created at the current Drive
  path (rclone `mkdir`); it then opens so **Use this folder** selects it.
- **Logs menu** — the trash menu in **History & resume** opens the reports folder
  or `upload.log`, and **Delete old upload logs…** removes `upload.log` plus all
  CSV reports (with confirmation). The resume ledger, batch folders and Drive
  files are never touched.
- **Delete a history row** — a trash button next to each **Resume** removes just
  that row from `wizard_state.json`; the trash on the **Unfinished** row clears
  `state.json` (the resume ledger) for that run. Neither touches batch folders,
  uploaded files or anything on Drive.
- **History & resume** — shows the last runs from `wizard_state.json` and, if
  the current ledger is incomplete, an **Unfinished: N/M batches verified**
  row with a **Resume** button. Resume re-points `config.json` at that run and
  starts the uploader again; verified files are skipped, not re-uploaded.
- **Any file type** — the wizard batches every regular file (not only MP4) and
  the uploader copies/verifies all of them; ExFAT `._*` and `.DS_Store`
  sidecars are ignored.
- **Preserve folder structure** — toggle it on to keep the source tree:
  batches are still 0.15–10 GB, but subfolders are recreated under the Drive
  destination and verification matches relative path + size (same filename in
  different folders is fine). Empty source folders are not uploaded.
- **First launch** — macOS may ask for access to the project folder
  (`.../Projects/Personal/FootageUploader`). Click **Allow** once.

Rebuild it from source with:

```sh
cd "/Users/rejuvenation/Data C (General)/Projects/Personal/FootageUploader/gui" && ./build_gui.sh
```


## Starting a new upload (wizard)

For the next event, double-click **`New Upload.command`** (a Desktop copy exists
too):

1. Drag the folder containing the new event's clips into the Terminal window.
2. Press Enter to reuse the last Drive destination, or paste a new one.
3. Pick a batch size (default 9 GB, allowed 0.15–10 GB; presets include 150 MB).
4. Check the plan and press Enter.

The wizard then:

- plans 0.15–10 GB batches (keeping camera/sub-folder groups together),
- writes `_manifest.csv` (including the original `rel_path`), `_README_upload.md`
  and `_undo_batches.sh`,
- moves the clips into `Batch NN - X.XGB` folders (same disk: instant),
- updates `config.json` and saves the run to `wizard_state.json`,
- starts the verified uploader automatically.

If the folder already has `Batch NN` folders, it offers to reuse them and just
launch the uploader. Nothing is compressed, copied or deleted.

Command-line equivalent:

```sh
python3 wizard.py --source "/Volumes/.../event" --remote-path "UC/2026/Event/Videos" --dry-run
```

## Keys (inside the uploader)

| key | action |
| --- | --- |
| `space` | start / pause (pause stops the current rclone run; space resumes) |
| `a` | toggle auto-advance (default **on** = continue to the next batch) |
| `n` | upload just the next queued batch |
| `v` | re-check Drive now (no upload) |
| `r` | reset failed batches and retry |
| `o` | open the Drive folder in the browser |
| `q` | quit — progress is saved; relaunch to resume |

Closing the window or pressing `q` mid-batch is safe: the ledger is saved and a
relaunch skips everything already verified.

## What “verified” means

After each batch, the uploader lists the Drive folder and matches **every
filename + exact byte size** against the local folder. With **Verify MD5
checksums** enabled it also compares each file's MD5 against Drive's; only then
is the batch marked `uploaded ✓`. A batch with one file already on Drive (the test clip) is
reported as `1 of 170 clips already on Drive`; the upload skips files that are
already present.

## Files

| file | purpose |
| --- | --- |
| `Start Upload.command` | double-click launcher (paused start, stays open) |
| `New Upload.command` | double-click wizard for a **new event** (Desktop copy too) |
| `Footage Uploader.app` | SwiftUI GUI on the Desktop (choose folder → prepare → upload) |
| `gui/FootageUploader.swift` | GUI source (SwiftUI) |
| `gui/build_gui.sh` | rebuilds the GUI app bundle |
| `gui_state.json` | GUI's last sources, destination, batch size and all option toggles |
| `gui_status.json` | live batch/progress snapshot written by the uploader for the GUI table |
| `reports/` | per-file CSV reports (created when the report option is on) |
| `uploader.py` | the uploader (Python 3 + bundled rclone) |
| `wizard.py` | batches a new event, writes manifest/undo, updates config + history |
| `restore.py` | after upload, moves files back to their original folders; tolerates deleted files |
| `wizard_state.json` | last-used source/destination/batch size + run history |
| `config.json` | source folder, Drive target, 2 transfers, autostart off |
| `rclone.conf` | saved Google Drive login (chmod 600; do not share/commit) |
| `bin/rclone` | rclone v1.75.2 binary |
| `state.json` | resume ledger (created on first run) |
| `upload.log` | timestamped history (created on first run) |
| `test_uploader.py` | 39 unit tests — `python3 -m unittest test_uploader -v` |
| `test_wizard.py` | 21 unit tests — `python3 test_wizard.py` |
| `test_restore.py` | 9 unit tests — `python3 -m unittest test_restore -v` |
| `Re-auth.command` | only if the Google login expires |
| `Stay Awake ON/OFF.command` | toggle the persistent no-sleep agent |

## Command line

```sh
python3 uploader.py             # normal TUI
python3 uploader.py --verify    # check only, uploads nothing (exit 1 until all 9 are up)
python3 uploader.py --headless  # plain progress log instead of TUI
python3 uploader.py --headless --start   # begin immediately (used by the GUI)
python3 uploader.py --bwlimit 20M        # cap bandwidth (rclone syntax)
python3 uploader.py --checksums          # verify MD5, not just size
python3 uploader.py --report reports     # write per-file CSV report
python3 uploader.py --schedule 01:00     # wait until 1 am, then start
python3 uploader.py --clean-logs         # delete upload.log + report CSVs (keeps ledger)
python3 uploader.py --no-public-viewer   # keep the destination folder private (default is link-viewer)
python3 uploader.py --status gui_status.json   # write live batch snapshot for the GUI
python3 wizard.py --keep-structure --source "/path/to/event"   # preserve the tree
python3 uploader.py --reset     # forget the ledger (does NOT delete Drive files)
```

## Keeping the Mac awake

`caffeinate` in the launcher keeps the Mac awake while the uploader runs, and a
login agent (`~/Library/LaunchAgents/com.rejuvenation.stayawake.plist`) keeps it
from idle-sleeping even after the Terminal window is closed:

- **`Stay Awake ON.command`** / **`Stay Awake OFF.command`** toggle it.
- The screen may still turn off — that is *display* sleep; the Mac and the
  upload keep running.
- Closing the lid still sleeps the Mac. Keep the lid open during the upload
  (a lid-closed run needs `sudo pmset -a disablesleep 1` — only with the Mac on
  a hard surface, never in a bag).

## Troubleshooting

- **“External SSD not mounted — waiting…”** — plug in / mount `Chris - T7`.
  It resumes by itself when the folder appears.
- **Token expired / “cannot reach Drive”** — double-click `Re-auth.command`,
  sign in, then start the uploader again.
- **Progress looks frozen / `RATE_LIMIT_EXCEEDED`, `Error 403` from Google** —
  rclone's *shared* OAuth project (202264815644) is being retired and its
  per-minute quota is exhausted, so transfers stall and retry. Fix:
  [OWN_CLIENT_ID.md](OWN_CLIENT_ID.md) — create your own free client ID (~10
  min), then re-auth and restart; uploads resume where they stopped.
- **Already uploaded manually?** — the run verifies by name+size first, so
  duplicates are skipped and reported (`duplicate name(s) on Drive`), never
  silently deleted.
- rclone's shared Google client ID is being retired during 2026; the personal
  client ID from `OWN_CLIENT_ID.md` is the permanent fix.
