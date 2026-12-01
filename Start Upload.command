#!/bin/zsh
# Mantai Halloween 2026 -> Google Drive batch uploader
# Double-click this file (or run it from Terminal) to open the uploader.
# It starts PAUSED: press SPACE to begin uploading.

cd "$(dirname "$0")" || exit 1

echo "🎃  Mantai Halloween 2026  →  Google Drive"
echo "    Source : /Volumes/Chris - T7/.../4. Mantai Haloween 2026/Dokum/1. All Vids"
echo "    Target : UC/2026/Organisasi/INFINITY/Event/Mantai Haloween 2026/Dokum/Videos"
echo "    Mode   : starts PAUSED — press SPACE to begin"
echo

# -i keeps the disk awake, -s keeps the Mac awake while the upload runs.
caffeinate -is python3 uploader.py
run_status=$?

echo
echo "──────────────────────────────────────────────────────────────"
echo "  Final Drive check (read-only, uploads nothing)"
echo "──────────────────────────────────────────────────────────────"
caffeinate -is python3 uploader.py --verify
echo
echo "Press Return to close this window."
read -r
exit $run_status
