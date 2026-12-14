#!/bin/bash
# Installs the virtual microphone HAL plug-in into /Library/Audio/Plug-Ins/HAL
# and restarts coreaudiod.  Needs root, so run it with sudo:
#
#   sudo scripts/install-driver.sh [path/to/A1962Audio.driver]
#
# Restarting coreaudiod interrupts audio for a moment and reloads every HAL
# plug-in on the machine, including the ones other applications installed.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    echo "this script needs root: run it with sudo" >&2
    exit 1
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="${1:-}"
if [ -z "$SOURCE" ]; then
    SOURCE="$ROOT/dist/A1962Audio.driver"
fi

DESTINATION="/Library/Audio/Plug-Ins/HAL/A1962Audio.driver"

if [ ! -f "$SOURCE/Contents/MacOS/A1962Audio" ]; then
    echo "no plug-in bundle at $SOURCE" >&2
    echo "build it first: scripts/build-driver.sh" >&2
    exit 1
fi

if [ -d "$DESTINATION" ]; then
    BACKUP="$DESTINATION.previous"
    rm -rf "$BACKUP"
    mv "$DESTINATION" "$BACKUP"
    echo "moved the installed bundle to $BACKUP"
fi

cp -R "$SOURCE" "$DESTINATION"
chown -R root:wheel "$DESTINATION"
chmod 755 "$DESTINATION" "$DESTINATION/Contents" "$DESTINATION/Contents/MacOS"
chmod 644 "$DESTINATION/Contents/Info.plist"
chmod 755 "$DESTINATION/Contents/MacOS/A1962Audio"

codesign --verify "$DESTINATION" && echo "signature verified"

echo "restarting coreaudiod"
launchctl kickstart -kp system/com.apple.audio.coreaudiod

echo
echo "installed $DESTINATION"
echo "check it with:  ./.build/release/remote-cli --voice-status"
echo "or in System Settings > Sound > Input, where it shows up as mac-sir"
