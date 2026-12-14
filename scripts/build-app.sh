#!/bin/bash
# Builds mac-sir.app without Xcode:
#   1. swift build (SwiftPM)
#   2. assemble the .app bundle by hand
#   3. code sign - with a stable local identity when one is available,
#      so the privacy grants survive a rebuild (TCC keys ad-hoc apps on
#      their cdhash, which changes with every build)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CONFIG="${1:-release}"
APP_NAME="mac-sir"
BUILD_DIR="$ROOT/.build/$CONFIG"
BUNDLE="$ROOT/dist/$APP_NAME.app"

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG"

echo "==> assembling $BUNDLE"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp "$BUILD_DIR/$APP_NAME" "$BUNDLE/Contents/MacOS/$APP_NAME"

# The binaries keep the source paths of the machine that built them in their
# debug info, and a home directory in a release is nobody's business.  Strip
# before signing: a strip afterwards would invalidate the signature.
strip -S -x "$BUNDLE/Contents/MacOS/$APP_NAME"

# The virtual microphone plug-in travels inside the app, so the voice page can
# install it without a terminal.
if [ -d "$ROOT/dist/A1962Audio.driver" ]; then
    cp -R "$ROOT/dist/A1962Audio.driver" "$BUNDLE/Contents/Resources/"
    echo "==> bundled the virtual microphone driver"
fi

# The privileged capture daemon travels inside the app too: the HCI panel
# installs it with an administrator password, so the app needs the binary,
# the launch daemon plist and the install script next to it.
if [ -x "$BUILD_DIR/mac-sir-hci-daemon" ]; then
    cp "$BUILD_DIR/mac-sir-hci-daemon" "$BUNDLE/Contents/Resources/"
    strip -S -x "$BUNDLE/Contents/Resources/mac-sir-hci-daemon"
    cp "$ROOT/scripts/install-hci-daemon.sh" "$BUNDLE/Contents/Resources/"
    cp "$ROOT/scripts/com.mac-sir.hci.plist" "$BUNDLE/Contents/Resources/"
    echo "==> bundled the capture daemon installer"
fi

# The interface translation tables travel inside the app.  SwiftPM builds them
# into a resource bundle next to the executable; the app looks for that bundle
# in its own Resources first, so a release without it would fall back to the
# Chinese text on every system.
RESOURCE_BUNDLE="$BUILD_DIR/mac-sir_RemoteCore.bundle"
if [ -d "$RESOURCE_BUNDLE" ]; then
    cp -R "$RESOURCE_BUNDLE" "$BUNDLE/Contents/Resources/"
    echo "==> bundled the interface translations"
else
    echo "!! the localization bundle $RESOURCE_BUNDLE is missing" >&2
    exit 1
fi

# The logo travels inside the app: the settings window shows it next to the
# title, and the bundle icon is built from the same picture.
if [ -f "$ROOT/Resources/mac-sir-logo.png" ]; then
    cp "$ROOT/Resources/mac-sir-logo.png" "$BUNDLE/Contents/Resources/"
    ICONSET="$BUNDLE/Contents/Resources/mac-sir.iconset"
    mkdir -p "$ICONSET"
    for size in 16 32 128 256 512; do
        sips -z "$size" "$size" "$ROOT/Resources/mac-sir-logo.png" \
            --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
        sips -z "$((size * 2))" "$((size * 2))" "$ROOT/Resources/mac-sir-logo.png" \
            --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o "$BUNDLE/Contents/Resources/mac-sir.icns"
    rm -rf "$ICONSET"
    echo "==> bundled the logo and the app icon"
fi

cat > "$BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>mac-sir</string>
    <key>CFBundleDisplayName</key><string>mac-sir</string>
    <key>CFBundleIdentifier</key><string>local.mac-sir</string>
    <key>CFBundleExecutable</key><string>mac-sir</string>
    <key>CFBundleIconFile</key><string>mac-sir.icns</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHumanReadableCopyright</key><string>Independent reimplementation.</string>
    <key>NSMicrophoneUsageDescription</key><string>按住 Siri 说话时，用这台 Mac 的麦克风采集语音。</string>
    <key>NSSpeechRecognitionUsageDescription</key><string>把按住 Siri 说的话转成文字，送进当前应用。</string>
    <key>NSBluetoothAlwaysUsageDescription</key><string>读取遥控器的电量（BLE 电池服务）。</string>
</dict>
</plist>
PLIST

# The permission prompts the system shows are localized the way AppKit expects:
# one InfoPlist.strings per language next to the app's resources.  The Chinese
# text stays in Info.plist itself, which is what a Chinese system falls back to.
mkdir -p "$BUNDLE/Contents/Resources/en.lproj"
cat > "$BUNDLE/Contents/Resources/en.lproj/InfoPlist.strings" <<'STRINGS'
NSMicrophoneUsageDescription = "Records with this Mac's microphone while Siri is held.";
NSSpeechRecognitionUsageDescription = "Turns what you say while holding Siri into text and sends it to the active app.";
NSBluetoothAlwaysUsageDescription = "Reads the remote's battery level over the BLE battery service.";
STRINGS

# A stable signing identity keeps the Input Monitoring / Accessibility
# grants valid across rebuilds.  TCC identifies an ad-hoc signed app by its
# cdhash, which changes with every build, so the grants would be dropped
# every time the app was rebuilt.
# Set A1962_SIGN_IDENTITY through the environment to sign with an identity
# that is already in the login keychain of the machine; without it the build
# signs ad-hoc.  No keychain and no password ever live in the repository.
SIGN_IDENTITY="${A1962_SIGN_IDENTITY:-}"

if [[ -n "$SIGN_IDENTITY" ]] && security find-identity -p codesigning 2>/dev/null | grep -q "$SIGN_IDENTITY"; then
  echo "==> codesign (stable identity: $SIGN_IDENTITY)"
  codesign --force --sign "$SIGN_IDENTITY" --timestamp=none "$BUNDLE"
else
  echo "==> codesign (ad-hoc - the privacy grants will be dropped on rebuild)"
  codesign --force --sign - --timestamp=none "$BUNDLE" 2>/dev/null || \
    codesign --force --sign - "$BUNDLE"
fi

echo "==> built $BUNDLE"
echo "    run: open '$BUNDLE'"
