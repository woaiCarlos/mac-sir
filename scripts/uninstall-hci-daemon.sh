#!/bin/bash
# Removes the privileged Bluetooth capture daemon.
set -euo pipefail

sudo /bin/launchctl bootout system/com.mac-sir.hci 2>/dev/null || true
sudo /bin/rm -f /Library/LaunchDaemons/com.mac-sir.hci.plist
sudo /bin/rm -rf /usr/local/libexec/mac-sir
sudo /bin/rm -f /var/run/mac-sir/hci.sock
sudo /bin/rm -f /var/run/mac-sir/status.json
sudo /bin/rmdir /var/run/mac-sir 2>/dev/null || true
echo "removed"
