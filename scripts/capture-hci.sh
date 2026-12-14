#!/bin/bash
# Records a short Bluetooth trace for offline analysis.
#
#   sudo scripts/capture-hci.sh 30 /tmp/a1962.hci
#
# While the trace is recorded the input stream is enabled on the system HID
# stack (Feature report 0xFF with [0xFF, 0xAF]) - without it the remote does
# not put its vendor reports on the wire at all.
#
# Afterwards:
#   ./.build/release/remote-cli --capture-file /tmp/a1962.hci
set -euo pipefail

SECONDS_TO_RUN="${1:-30}"
OUT="${2:-/tmp/a1962.hci}"
RAW="${OUT%.hci}.txt"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DAEMON="$ROOT/.build/release/mac-sir-hci-daemon"
CLI="$ROOT/.build/release/remote-cli"

if [[ ! -x "$DAEMON" ]]; then
    echo "build first: swift build -c release"
    exit 1
fi

# The capture tool. Apple's PacketLogger ships with "Additional Tools for
# Xcode"; the last entry is the copy that is already on this machine.
#
# The tool needs PacketDecoder.framework next to it (its rpath is
# "@executable_path/../Frameworks"), so a candidate is only accepted when
# that framework is there - otherwise it dies with a dyld error.
TOOL="${A1962_PACKETLOGGER:-}"
if [[ -z "$TOOL" ]]; then
    for CANDIDATE in \
        "/Applications/PacketLogger.app/Contents/Resources/packetlogger" \
        "/Applications/Xcode.app/Contents/Developer/Applications/PacketLogger.app/Contents/Resources/packetlogger" \
        "/usr/local/libexec/mac-sir/PacketLogger.app/Contents/Resources/packetlogger"; do
        if [[ -x "$CANDIDATE" && -d "$(dirname "$CANDIDATE")/../Frameworks/PacketDecoder.framework" ]]; then
            TOOL="$CANDIDATE"
            break
        fi
    done
fi

if [[ -z "$TOOL" ]]; then
    echo "no usable packetlogger found."
    echo "it needs Contents/Resources/packetlogger AND Contents/Frameworks/PacketDecoder.framework"
    echo "install Additional Tools for Xcode, or run scripts/install-hci-daemon.sh"
    exit 1
fi
echo "capture tool: $TOOL"

# Two packet logger taps share one capture session, so quit any other
# tool that already captures Bluetooth before starting a trace.

echo "hold the touch surface and move the remote during the next $SECONDS_TO_RUN seconds"

sudo "$DAEMON" --packetlogger "$TOOL" --capture "$OUT" --raw "$RAW" --seconds "$SECONDS_TO_RUN" &
DAEMON_PID=$!

# Enable the input stream while the trace runs.
if [[ -x "$CLI" ]]; then
    "$CLI" --seconds "$SECONDS_TO_RUN" > "${RAW%.txt}-hid.log" 2>&1 &
    CLI_PID=$!
fi

wait $DAEMON_PID || true
if [[ -n "${CLI_PID:-}" ]]; then kill $CLI_PID 2>/dev/null || true; fi

echo "capture written to $OUT (raw text: $RAW)"
echo "analyse it with: $CLI --capture-file $OUT"
