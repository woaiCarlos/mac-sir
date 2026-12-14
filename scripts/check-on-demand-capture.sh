#!/bin/bash
# End to end check of the on-demand capture of the HCI daemon.
#
#   bash scripts/check-on-demand-capture.sh
#
# The check needs no root and touches nothing of the running installation:
# the daemon, the fake capture tool, the socket and the status file all live
# in a temporary directory that is removed again at the end.  The capture
# tool is a fake one - a small script that prints one line in the format the
# daemon parses and then keeps running until it is stopped.
#
# Every check prints PASS or FAIL; the exit code is not zero when a check
# failed.
#
# "set -e" is deliberately left out: a check that fails has to be reported,
# not to end the script at the first problem.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DAEMON="$ROOT/.build/release/mac-sir-hci-daemon"

if [[ ! -x "$DAEMON" ]]; then
    echo "build first: swift build -c release"
    exit 1
fi

if ! command -v python3 > /dev/null 2>&1; then
    echo "python3 is needed to talk to the socket of the daemon"
    exit 1
fi

# The directory of this run.  The name of the temporary directory must not
# end in a slash: the daemon hands the path of the capture tool to the
# system, which writes it with a single slash where the script wrote two -
# and a pattern with two slashes would not match the tool any more.
BASE="${TMPDIR:-/tmp}"
WORK="$(mktemp -d "${BASE%/}/msir.XXXXXX")"
echo "work directory: $WORK"

# Every process of this run lives below the work directory, so the pattern
# below only ever matches the processes of this check - never a daemon or a
# tool of the installation that happens to run on this machine.
PROCESS_PATTERN="$(printf '%s' "$WORK" | sed 's/[^a-zA-Z0-9_-]/\\&/g')"

DAEMON_PIDS=""
DAEMON_PID=""
CHECKS=0
FAILED=0

cleanup() {
    local pid
    for pid in $(pgrep -f "$PROCESS_PATTERN" 2>/dev/null); do
        kill -TERM "$pid" 2>/dev/null
    done
    sleep 0.3
    for pid in $(pgrep -f "$PROCESS_PATTERN" 2>/dev/null); do
        kill -9 "$pid" 2>/dev/null
    done
    rm -rf "$WORK"
}
trap cleanup EXIT INT TERM

pass() {
    CHECKS=$((CHECKS + 1))
    echo "PASS - $1"
}

fail() {
    CHECKS=$((CHECKS + 1))
    FAILED=$((FAILED + 1))
    if [[ -n "${2:-}" ]]; then
        echo "FAIL - $1 ($2)"
    else
        echo "FAIL - $1"
    fi
}

# --- the fake capture tool -------------------------------------------------

# The tool prints one line in the "nhdr" format the daemon parses - so the
# daemon sees a capture that works - and keeps running until it is stopped.
# The stubborn one ignores SIGTERM, so the daemon has to kill it.
mkdir -p "$WORK/tools"
cat > "$WORK/tools/packetlogger" <<'TOOL'
#!/usr/bin/env python3
"""A fake packetlogger for the check of the on-demand capture."""
import signal
import sys
import time

if "stubborn" in sys.argv[0]:
    # A tool that ignores SIGTERM: the daemon has to kill it.
    signal.signal(signal.SIGTERM, signal.SIG_IGN)

print("Dec 04 09:43:53.433  C08X41ACJ90P  0x005C  RECV  "
      "5C 20 14 00 10 00 04 00 01 00 08 00 00 00 00 00 1B 00 00 00 00 00 00 00 00 00 00 00",
      flush=True)
while True:
    time.sleep(0.2)
TOOL
cp "$WORK/tools/packetlogger" "$WORK/tools/packetlogger-stubborn"
chmod +x "$WORK/tools/packetlogger" "$WORK/tools/packetlogger-stubborn"

# --- the client ------------------------------------------------------------

cat > "$WORK/client.py" <<'CLIENT'
#!/usr/bin/env python3
"""A client of the capture daemon: it connects, sends the commands it is
given, waits and goes away again."""
import socket
import sys
import time

path = sys.argv[1]
hold = float(sys.argv[2])
commands = sys.argv[3:]

sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
sock.connect(path)
for command in commands:
    sock.sendall((command + "\n").encode())
time.sleep(hold)
sock.close()
CLIENT

# --- the reader of the status file ----------------------------------------

cat > "$WORK/status_reader.py" <<'READER'
#!/usr/bin/env python3
"""Reads the status file of the daemon again and again while it is refreshed.

The daemon writes the file every two seconds and the app reads it every two
seconds as well.  Every read has to give a file that can be parsed as JSON
and that carries the tool state - a reader that catches the file in the
middle of a write would see an empty one."""
import json
import os
import sys
import time

path = sys.argv[1]
count = int(sys.argv[2])
span = float(sys.argv[3])

# count == 0 reads as fast as it can for `span` seconds.  A write that is
# not atomic leaves the file empty for a few microseconds, and a reader
# that sleeps between its reads misses that window most of the time.
step = span / count if count else 0.0
deadline = time.monotonic() + span
failures = []
versions = set()
index = 0
while True:
    if count:
        if index >= count:
            break
    elif time.monotonic() >= deadline:
        break
    try:
        with open(path) as handle:
            data = json.load(handle)
    except Exception as error:
        failures.append("read %d: %r" % (index, error))
    else:
        if "toolState" not in data:
            failures.append("read %d: no toolState" % index)
    try:
        versions.add(os.stat(path).st_mtime_ns)
    except OSError:
        pass
    index += 1
    if step:
        time.sleep(step)

if failures:
    print("; ".join(failures[:5]))
    sys.exit(1)
if len(versions) < 2:
    print("the file was not refreshed while it was read")
    sys.exit(2)
print("%d reads, %d versions of the file" % (index, len(versions)))
READER

# --- a writer that does what the daemon did before the atomic write -----

cat > "$WORK/status_writer_nonatomic.py" <<'WRITER'
#!/usr/bin/env python3
"""Writes a status file in place: the file is truncated and filled again,
so a reader can catch it empty - the way the daemon wrote it before the
status file became an atomic write."""
import sys
import time

path = sys.argv[1]
span = float(sys.argv[2])
payload = '{"toolState":"standby","detail":"","packetCount":1,"reportCount":0,"updatedAt":"2026-12-11T00:00:00Z","protocolVersion":1}'

deadline = time.monotonic() + span
while time.monotonic() < deadline:
    with open(path, "w") as handle:
        handle.write(payload)
WRITER

# --- helpers ---------------------------------------------------------------

# The value of one field of the status file; nothing when the file is not
# there or cannot be read.
status_field() {
    python3 - "$1" "$2" 2>/dev/null <<'PY'
import json
import sys

try:
    with open(sys.argv[1]) as handle:
        data = json.load(handle)
except Exception:
    sys.exit(3)
value = data.get(sys.argv[2])
if value is None:
    sys.exit(4)
print(value)
PY
}

status_is() {
    [[ "$(status_field "$1" "$2" 2>/dev/null)" = "$3" ]]
}

log_has() {
    grep -q -- "$2" "$1"
}

# How often a pattern is in the log; zero is a normal answer here.
count_in_log() {
    grep -c -- "$2" "$1" 2>/dev/null || true
}

# The pids of the fake tool of the current scenario.  The daemon is left
# out: its command line holds the path of the tool as well.
tool_pids() {
    local pid
    for pid in $(pgrep -f "$TOOL" 2>/dev/null); do
        case " $DAEMON_PIDS " in
            *" $pid "*) continue ;;
        esac
        echo "$pid"
    done
}

tool_running() {
    [[ -n "$(tool_pids)" ]]
}

# Waits for a condition; every try is about a tenth of a second.
LAST_TRIES=0
wait_until() {
    local tries="$1" condition="$2" i=0
    while [ "$i" -lt "$tries" ]; do
        if eval "$condition" > /dev/null 2>&1; then
            LAST_TRIES="$i"
            return 0
        fi
        i=$((i + 1))
        sleep 0.1
    done
    LAST_TRIES="$tries"
    return 1
}

prepare() {
    SCENARIO="$WORK/$1"
    rm -rf "$SCENARIO"
    mkdir -p "$SCENARIO/bin" "$SCENARIO/Frameworks/PacketDecoder.framework"
    # The stubborn tool keeps the word in its name: that is how it knows
    # that it has to ignore SIGTERM.
    if [[ "$2" = "stubborn" ]]; then
        cp "$WORK/tools/packetlogger-stubborn" "$SCENARIO/bin/packetlogger-stubborn"
        TOOL="$SCENARIO/bin/packetlogger-stubborn"
    else
        cp "$WORK/tools/packetlogger" "$SCENARIO/bin/packetlogger"
        TOOL="$SCENARIO/bin/packetlogger"
    fi
    chmod +x "$TOOL"
    SOCKET="$SCENARIO/hci.sock"
    STATUS="$SCENARIO/status.json"
    LOG="$SCENARIO/daemon.log"
}

start_daemon() {
    "$DAEMON" --serve "$SOCKET" --status "$STATUS" --packetlogger "$TOOL" "$@" > "$LOG" 2>&1 &
    DAEMON_PID=$!
    DAEMON_PIDS="$DAEMON_PIDS $DAEMON_PID"
    wait_until 60 "log_has '$LOG' 'listening on'"
}

stop_daemon() {
    if [[ -n "$DAEMON_PID" ]]; then
        kill -TERM "$DAEMON_PID" 2>/dev/null
        wait "$DAEMON_PID" 2>/dev/null
        DAEMON_PID=""
    fi
}

client() {
    python3 "$WORK/client.py" "$SOCKET" "$@"
}

# --- 1: the daemon writes its status ---------------------------------------

check_status_file() {
    prepare "s1" plain
    if ! start_daemon; then
        fail "1a the daemon starts and listens"
        return
    fi
    pass "1a the daemon starts and listens"
    if wait_until 30 "status_field '$STATUS' protocolVersion > /dev/null"; then
        pass "1b the daemon writes a status file with the protocol version"
    else
        fail "1b the daemon writes a status file with the protocol version" "no protocolVersion in $STATUS"
    fi
    if [[ "$(status_field "$STATUS" protocolVersion 2>/dev/null)" = "1" ]]; then
        pass "1c the status says which protocol the daemon speaks"
    else
        fail "1c the status says which protocol the daemon speaks" "got $(status_field "$STATUS" protocolVersion 2>/dev/null)"
    fi
    stop_daemon
}

# --- 2: an old client that says nothing ------------------------------------

check_old_client() {
    prepare "s2" plain
    if ! start_daemon; then
        fail "2a the daemon starts and listens"
        return
    fi
    if wait_until 60 "tool_running"; then
        pass "2a the daemon starts the capture tool when it comes up"
    else
        fail "2a the daemon starts the capture tool when it comes up"
        stop_daemon
        return
    fi
    client 0.7 &
    local client_pid=$!
    wait "$client_pid"
    if tool_running; then
        pass "2b a client that says nothing leaves the tool running"
    else
        fail "2b a client that says nothing leaves the tool running"
    fi
    if wait_until 30 "log_has '$LOG' 'disconnected → capture on'"; then
        pass "2c the daemon keeps the capture when the client goes away"
    else
        fail "2c the daemon keeps the capture when the client goes away" "$(tail -5 "$LOG")"
    fi
    stop_daemon
}

# --- 3: capture off --------------------------------------------------------

check_capture_off() {
    prepare "s3" plain
    if ! start_daemon; then
        fail "3a the daemon starts and listens"
        return
    fi
    client 1.0 "capture off" &
    local client_pid=$!
    if wait_until 40 "status_is '$STATUS' toolState standby"; then
        pass "3a capture off brings the daemon to standby"
    else
        fail "3a capture off brings the daemon to standby" "$(tail -5 "$LOG")"
    fi
    wait "$client_pid"
    if ! tool_running; then
        pass "3b capture off stops the capture tool"
    else
        fail "3b capture off stops the capture tool" "still running: $(tool_pids)"
    fi
    stop_daemon
}

# --- 4: capture on ---------------------------------------------------------

check_capture_on() {
    prepare "s4" plain
    if ! start_daemon; then
        fail "4a the daemon starts and listens"
        return
    fi
    client 1.0 "capture off" &
    local first=$!
    wait_until 40 "status_is '$STATUS' toolState standby"
    wait "$first"
    client 1.5 "capture on" &
    local second=$!
    if wait_until 60 "tool_running"; then
        pass "4a capture on starts the capture tool again"
    else
        fail "4a capture on starts the capture tool again" "$(tail -5 "$LOG")"
    fi
    if wait_until 40 "status_is '$STATUS' toolState running"; then
        pass "4b the status says that the capture runs"
    else
        fail "4b the status says that the capture runs" "$(tail -5 "$LOG")"
    fi
    wait "$second"
    stop_daemon
}

# --- 5: the client goes away -----------------------------------------------

check_client_gone() {
    prepare "s5" plain
    if ! start_daemon; then
        fail "5a the daemon starts and listens"
        return
    fi
    client 0.7 "capture on" &
    local client_pid=$!
    wait "$client_pid"
    if wait_until 40 "status_is '$STATUS' toolState standby"; then
        pass "5a a client that goes away leaves the daemon in standby"
    else
        fail "5a a client that goes away leaves the daemon in standby" "$(tail -5 "$LOG")"
    fi
    if ! tool_running; then
        pass "5b the capture tool is gone when the client is gone"
    else
        fail "5b the capture tool is gone when the client is gone" "still running: $(tool_pids)"
    fi
    stop_daemon
}

# --- 6: off and on in a row ------------------------------------------------

check_off_and_on() {
    prepare "s6" plain
    if ! start_daemon; then
        fail "6a the daemon starts and listens"
        return
    fi
    client 1.5 "capture off" "capture on" &
    local client_pid=$!
    if wait_until 50 "[[ \$(count_in_log '$LOG' 'capture tool started') -ge 2 ]]"; then
        pass "6a capture on after capture off starts the tool again at once"
    else
        fail "6a capture on after capture off starts the tool again at once" "$(tail -8 "$LOG")"
    fi
    if [[ "$(count_in_log "$LOG" 'capture tool exited with status')" = "0" ]]; then
        pass "6b the tool that was stopped on request is not reported as a crash"
    else
        fail "6b the tool that was stopped on request is not reported as a crash" "$(count_in_log "$LOG" 'capture tool exited with status') lines"
    fi
    wait "$client_pid"
    stop_daemon
}

# --- 7: a tool that ignores SIGTERM, stopped on request --------------------

check_stubborn_on_request() {
    prepare "s7" stubborn
    if ! start_daemon; then
        fail "7a the daemon starts and listens"
        return
    fi
    local started=$SECONDS
    client 0.5 "capture off" &
    local client_pid=$!
    if wait_until 45 "log_has '$LOG' 'did not stop on request and was killed'"; then
        pass "7a a tool that ignores SIGTERM is killed when it is stopped"
    else
        fail "7a a tool that ignores SIGTERM is killed when it is stopped" "$(tail -5 "$LOG")"
    fi
    if wait_until 20 "status_is '$STATUS' toolState standby"; then
        pass "7b the daemon reaches standby after the stubborn tool was killed"
    else
        fail "7b the daemon reaches standby after the stubborn tool was killed" "$(tail -5 "$LOG")"
    fi
    local elapsed=$((SECONDS - started))
    # The tool is killed three seconds after it was asked to stop; eight
    # seconds leave room for a machine that is busy, which measured four
    # seconds for this step.
    if [[ "$elapsed" -le 8 ]]; then
        pass "7c the daemon is in standby within eight seconds (${elapsed}s)"
    else
        fail "7c the daemon is in standby within eight seconds" "took ${elapsed}s"
    fi
    wait "$client_pid"
    if ! tool_running; then
        pass "7d no stubborn tool is left behind"
    else
        fail "7d no stubborn tool is left behind" "still running: $(tool_pids)"
    fi
    stop_daemon
}

# --- 8: a tool that ignores SIGTERM, daemon goes down ----------------------

check_stubborn_on_shutdown() {
    prepare "s8" stubborn
    if ! start_daemon; then
        fail "8a the daemon starts and listens"
        return
    fi
    if ! wait_until 60 "tool_running"; then
        fail "8b the capture tool runs"
        stop_daemon
        return
    fi
    pass "8b the capture tool runs"
    kill -TERM "$DAEMON_PID"
    if wait_until 60 "log_has '$LOG' 'did not stop on shutdown and was killed'"; then
        pass "8c the daemon kills a tool that ignores SIGTERM when it goes down"
    else
        fail "8c the daemon kills a tool that ignores SIGTERM when it goes down" "$(tail -5 "$LOG")"
    fi
    wait "$DAEMON_PID" 2>/dev/null
    DAEMON_PID=""
    if ! tool_running; then
        pass "8d no stubborn tool is left behind"
    else
        fail "8d no stubborn tool is left behind" "still running: $(tool_pids)"
    fi
}

# --- 9: a tool that ignores SIGTERM, daemon runs for two seconds -----------

check_stubborn_with_seconds() {
    prepare "s9" stubborn
    "$DAEMON" --capture "$SCENARIO/capture.hci" --seconds 2 --status "$STATUS" --packetlogger "$TOOL" > "$LOG" 2>&1 &
    DAEMON_PID=$!
    DAEMON_PIDS="$DAEMON_PIDS $DAEMON_PID"
    if wait_until 60 "tool_running"; then
        pass "9a the daemon runs the capture tool"
    else
        fail "9a the daemon runs the capture tool"
        stop_daemon
        return
    fi
    wait "$DAEMON_PID" 2>/dev/null
    local daemon_exit=$?
    DAEMON_PID=""
    if [[ "$daemon_exit" -eq 0 ]]; then
        pass "9b the daemon ends by itself after two seconds"
    else
        fail "9b the daemon ends by itself after two seconds" "exit $daemon_exit"
    fi
    if ! tool_running; then
        pass "9c no stubborn tool is left behind"
    else
        fail "9c no stubborn tool is left behind" "still running: $(tool_pids)"
    fi
}

# --- 10: the status file stays readable while it is refreshed ------------

check_status_refresh() {
    prepare "s10" plain
    if ! start_daemon; then
        fail "10a the status file is readable and parsable while it is refreshed"
        return
    fi
    # The daemon refreshes the status every two seconds, and a write that
    # is not atomic leaves the file empty for a few microseconds.  The
    # reader therefore reads as fast as it can for five seconds, which
    # covers two refreshes: every single read has to give a file that can
    # be parsed.
    local output reader_exit writer_pid
    output="$(python3 "$WORK/status_reader.py" "$STATUS" 0 5.0 2>&1)"
    reader_exit=$?
    if [[ "$reader_exit" -eq 0 ]]; then
        pass "10a the status file is readable and parsable while it is refreshed ($output)"
    else
        fail "10a the status file is readable and parsable while it is refreshed" "$output"
    fi
    # The same reader against a file that is written in place, the way the
    # daemon wrote it before the atomic write: it has to catch that, or it
    # would not notice a regression either.
    printf '%s' '{"toolState":"standby","detail":"","packetCount":1,"reportCount":0,"updatedAt":"2026-12-11T00:00:00Z","protocolVersion":1}' > "$WORK/nonatomic.json"
    python3 "$WORK/status_writer_nonatomic.py" "$WORK/nonatomic.json" 1.5 &
    writer_pid=$!
    output="$(python3 "$WORK/status_reader.py" "$WORK/nonatomic.json" 0 1.5 2>&1)"
    reader_exit=$?
    wait "$writer_pid" 2>/dev/null
    if [[ "$reader_exit" -eq 1 ]]; then
        pass "10b the reader catches a status file that is written in place ($output)"
    else
        fail "10b the reader catches a status file that is written in place" "reader exit $reader_exit: $output"
    fi
    stop_daemon
}

check_status_file
check_old_client
check_capture_off
check_capture_on
check_client_gone
check_off_and_on
check_stubborn_on_request
check_stubborn_on_shutdown
check_stubborn_with_seconds
check_status_refresh

echo ""
if [[ "$FAILED" -eq 0 ]]; then
    echo "all $CHECKS checks passed"
    exit 0
fi
echo "$FAILED of $CHECKS checks failed"
exit 1
