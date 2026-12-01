#!/bin/zsh
# New upload wizard — double-click this to batch a new event and start the
# verified uploader. It remembers the last Drive destination and settings.
cd "$(dirname "$0")" || exit 1

caffeinate -is python3 wizard.py "$@"
status=$?

echo
echo "Press Return to close this window."
read -r
exit $status
