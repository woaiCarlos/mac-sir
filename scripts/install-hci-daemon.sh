#!/bin/bash
# Installs the privileged Bluetooth capture daemon.
#
# macOS only hands out a live Bluetooth trace to a privileged process, so the
# capture runs as a root launchd daemon and pushes the packets to the app over
# a unix domain socket.
#
#   sudo scripts/install-hci-daemon.sh
#
# The daemon needs Apple's packetlogger tool ("Additional Tools for Xcode").
# It is looked up in the usual places and installed next to the daemon, so the
# launch daemon does not depend on where it was found.
#
# The tool is not a single file: its Mach-O rpath is
# "@executable_path/../Frameworks", so PacketDecoder.framework has to sit next
# to it. Copying only the binary makes the tool die with a dyld error, which
# looks like "the daemon runs, the socket connects, but no packets arrive".
# The runtime is therefore copied with its layout intact:
#
#   /usr/local/libexec/mac-sir/PacketLogger.app/Resources/packetlogger
#   /usr/local/libexec/mac-sir/PacketLogger.app/Frameworks/PacketDecoder.framework
set -euo pipefail

PREFIX="/usr/local/libexec/mac-sir"
DAEMON="$PREFIX/mac-sir-hci-daemon"
TOOLDIR="$PREFIX/PacketLogger.app"
PLIST="/Library/LaunchDaemons/com.mac-sir.hci.plist"
RUNDIR="/var/run/mac-sir"
SOCKET="$RUNDIR/hci.sock"
LOGDIR="/var/log/mac-sir"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# Both paths may be given, so the same script works from the build tree and
# from inside the app bundle, where the app passes its own Resources.
DAEMON_SOURCE="${1:-$ROOT/.build/release/mac-sir-hci-daemon}"
PLIST_SOURCE="${2:-$ROOT/scripts/com.mac-sir.hci.plist}"

if [[ ! -x "$DAEMON_SOURCE" ]]; then
    echo "no daemon binary at $DAEMON_SOURCE"
    echo "build first: swift build -c release"
    exit 1
fi
if [[ ! -f "$PLIST_SOURCE" ]]; then
    echo "no launch daemon plist at $PLIST_SOURCE"
    exit 1
fi

# Runs a command with root rights. The script is meant to be started with
# "sudo scripts/install-hci-daemon.sh"; when it already runs as root the
# command is executed directly, so no second password prompt appears.
if [[ "$(id -u)" -eq 0 ]]; then
    run_root() { "$@"; }
else
    run_root() { sudo "$@"; }
fi

# --- Apple's capture tool ---------------------------------------------------
# Every candidate is a PacketLogger.app bundle. Its binary lives in
# Contents/Resources, the framework it needs in Contents/Frameworks.
SOURCE=""
for CANDIDATE in \
    "/Applications/PacketLogger.app" \
    "/Applications/Xcode.app/Contents/Developer/Applications/PacketLogger.app" \
    "/Applications/Xcode-beta.app/Contents/Developer/Applications/PacketLogger.app"; do
    if [[ -x "$CANDIDATE/Contents/Resources/packetlogger" \
       && -d "$CANDIDATE/Contents/Frameworks/PacketDecoder.framework" ]]; then
        SOURCE="$CANDIDATE/Contents/Resources/packetlogger"
        break
    fi
done

# A plain runtime folder (Resources/ + Frameworks/, no .app wrapper) works
# too - that is how the tool is laid out inside the app bundle anyway.
if [[ -z "$SOURCE" ]]; then
    for CANDIDATE in \
        "/usr/local/libexec/mac-sir/PacketLogger.app" \
        "$HOME/Downloads/DSH-杂项/output/voxa-backup-20261127-183315/tvvoice-usbmic.removed/packetlogger-runtime"; do
        if [[ -x "$CANDIDATE/Resources/packetlogger" \
           && -d "$CANDIDATE/Frameworks/PacketDecoder.framework" ]]; then
            SOURCE="$CANDIDATE/Resources/packetlogger"
            break
        fi
    done
fi

if [[ -z "$SOURCE" ]]; then
    echo "no usable packetlogger found."
    echo "it needs both Contents/Resources/packetlogger and Contents/Frameworks/PacketDecoder.framework"
    echo "install 'Additional Tools for Xcode' and run this script again."
    exit 1
fi
echo "capture tool: $SOURCE"

echo "installing $DAEMON"
run_root /usr/bin/install -d -m 0755 "$PREFIX"
run_root /usr/bin/install -m 0755 "$DAEMON_SOURCE" "$DAEMON"

# The whole runtime, so the tool keeps the layout its rpath expects:
# the executable sits in Resources/, the framework in Frameworks/ next to it.
run_root /bin/rm -rf "$TOOLDIR"
run_root /usr/bin/install -d -m 0755 "$TOOLDIR/Resources" "$TOOLDIR/Frameworks"
run_root /usr/bin/install -m 0755 "$SOURCE" "$TOOLDIR/Resources/packetlogger"
# The framework sits two levels up from the executable in both layouts
# (Contents/Resources/packetlogger and Resources/packetlogger).
run_root /usr/bin/ditto "$(/usr/bin/dirname "$SOURCE")/../Frameworks/PacketDecoder.framework" \
    "$TOOLDIR/Frameworks/PacketDecoder.framework"
# The quarantine flag would block the tool when launchd starts it, and the
# provenance flag makes the system treat the copy as an unknown binary.
run_root /usr/bin/xattr -dr com.apple.quarantine "$TOOLDIR" 2>/dev/null || true
run_root /usr/bin/xattr -dr com.apple.provenance "$TOOLDIR" 2>/dev/null || true

run_root /usr/bin/install -d -m 0755 "$RUNDIR"
run_root /usr/bin/install -d -m 0755 "$LOGDIR"

# The launch daemon gets the tool path baked in.
#
# The plist is written into a directory only root may write into: a file
# in /tmp could be a symlink a local user prepared, and the redirect
# would follow it and have root truncate and overwrite whatever it points
# at.  The whole write is one privileged command, so the redirect runs as
# root inside a directory no other user can touch.
PLIST_TMP="$(run_root /usr/bin/mktemp "$RUNDIR/hci.plist.XXXXXX")"
run_root /bin/sh -c 'exec /usr/bin/sed -e "s|__PACKETLOGGER__|$1|g" "$2" > "$3"' \
    sh "$TOOLDIR/Resources/packetlogger" "$PLIST_SOURCE" "$PLIST_TMP"
run_root /usr/bin/install -m 0644 "$PLIST_TMP" "$PLIST"
run_root /bin/rm -f "$PLIST_TMP"

run_root /bin/launchctl bootout system/com.mac-sir.hci 2>/dev/null || true
# bootout returns before the job has really left the domain; bootstrapping
# straight into it fails with "Bootstrap failed: 5: Input/output error" and
# leaves the capture dead.  Wait, and try once more before giving up.
sleep 3
if ! run_root /bin/launchctl bootstrap system "$PLIST"; then
    sleep 5
    run_root /bin/launchctl bootstrap system "$PLIST"
fi

echo
sleep 3
echo "installed. the socket is $SOCKET"
echo "the daemon log is $LOGDIR/hci-daemon.log"
echo "the daemon status is $RUNDIR/status.json"
echo
echo "--- verification ---"
if [[ -f "$RUNDIR/status.json" ]]; then
    /bin/cat "$RUNDIR/status.json"
else
    echo "no status file yet"
fi
echo
echo "the capture tool only runs while the app asks for it (speaking, or the HCI panel is open);"
echo '"standby" in the status above is the normal state.'
echo "check the log with:  sudo tail -f $LOGDIR/hci-daemon.log"
echo "the app picks the daemon up automatically (see the panel: 抓包状态)"
