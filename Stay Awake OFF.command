#!/bin/zsh
# Turn the persistent stay-awake agent OFF so the Mac can sleep normally again.
# Note: a running uploader keeps its own caffeinate protection, so an active
# upload is not affected by this.
u=$(id -u)
launchctl bootout "gui/$u/com.rejuvenation.stayawake" 2>/dev/null
launchctl disable "gui/$u/com.rejuvenation.stayawake" 2>/dev/null
echo "Stay-awake: OFF — normal sleep behaviour restored (until you turn it on again)."
echo "Press Return to close."
read -r
