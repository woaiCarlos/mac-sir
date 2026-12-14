#!/bin/bash
# Removes the virtual microphone HAL plug-in and restarts coreaudiod.
# Needs root, so run it with sudo:
#
#   sudo scripts/uninstall-driver.sh
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    echo "this script needs root: run it with sudo" >&2
    exit 1
fi

DESTINATION="/Library/Audio/Plug-Ins/HAL/A1962Audio.driver"

if [ ! -d "$DESTINATION" ]; then
    echo "nothing to remove: $DESTINATION does not exist"
else
    rm -rf "$DESTINATION"
    echo "removed $DESTINATION"
fi

if [ -d "$DESTINATION.previous" ]; then
    echo "left $DESTINATION.previous in place; remove it by hand if you do not need it"
fi

echo "restarting coreaudiod"
launchctl kickstart -kp system/com.apple.audio.coreaudiod
