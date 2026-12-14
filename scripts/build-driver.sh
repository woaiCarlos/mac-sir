#!/bin/bash
# Builds the virtual microphone HAL plug-in bundle (ad hoc signed, no
# Developer ID) and, with --selftest, the harness that drives the plug-in
# source with a mock host.
#
#   scripts/build-driver.sh              build dist/A1962Audio.driver
#   scripts/build-driver.sh --selftest   also build and run the harness
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="$ROOT/AudioDriver"
BUNDLE="$ROOT/dist/A1962Audio.driver"
BUILD="$ROOT/.build/driver"

run_selftest=0
for argument in "$@"; do
    case "$argument" in
        --selftest) run_selftest=1 ;;
        *) echo "unknown option: $argument" >&2; exit 2 ;;
    esac
done

mkdir -p "$BUILD"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS"
cp "$SOURCE/Info.plist" "$BUNDLE/Contents/Info.plist"

clang -bundle -O2 -fvisibility=hidden -Wall -Wextra -Wno-unused-parameter \
    -framework CoreFoundation \
    -o "$BUNDLE/Contents/MacOS/A1962Audio" "$SOURCE/A1962AudioDriver.c"

# The kernel refuses unsigned code on Apple silicon, so the bundle is signed
# ad hoc.  That is enough for coreaudiod to load it on this machine; it is not
# enough to ship it to other machines.
codesign --force --sign - --timestamp=none "$BUNDLE" >/dev/null

echo "built $BUNDLE"
echo "  factory symbol: $(nm -gU "$BUNDLE/Contents/MacOS/A1962Audio" | grep -c A1962Audio_Create) exported"
echo "  linked against:"
otool -L "$BUNDLE/Contents/MacOS/A1962Audio" | tail -n +2 | sed 's/^/    /'
codesign --verify --verbose=1 "$BUNDLE" 2>&1 | sed 's/^/  /'

if [ "$run_selftest" -eq 1 ]; then
    clang -O1 -g -Wall -Wextra -Wno-unused-parameter -framework CoreFoundation \
        -o "$BUILD/hal-selftest" "$SOURCE/hal-selftest.c"
    echo "running the plug-in self check"
    "$BUILD/hal-selftest"
fi
