#!/bin/zsh
# Turn the persistent stay-awake agent back ON (also happens automatically at login).
u=$(id -u)
launchctl enable "gui/$u/com.rejuvenation.stayawake" 2>/dev/null
launchctl bootstrap "gui/$u" "$HOME/Library/LaunchAgents/com.rejuvenation.stayawake.plist" 2>/dev/null \
  || launchctl kickstart -k "gui/$u/com.rejuvenation.stayawake" 2>/dev/null
echo "Stay-awake: ON — the Mac will not idle-sleep until you turn this off or log out."
echo "Press Return to close."
read -r
