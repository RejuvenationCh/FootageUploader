#!/bin/zsh
# Refresh the Google Drive login used by the uploader.
# Use this only if the uploader says the token expired / Drive is unreachable.

cd "$(dirname "$0")" || exit 1

echo "Re-authorising rclone for Google Drive…"
echo "A browser window will open — sign in with the account that owns the Drive."
echo

./bin/rclone config reconnect gdrive: --config ./rclone.conf
status=$?

echo
if [ $status -eq 0 ]; then
  echo "✓ Login refreshed. You can close this window and start the uploader again."
else
  echo "✗ Re-auth did not finish (exit $status). Run it again, or tell me what it printed."
fi
echo "Press Return to close."
read -r
exit $status
