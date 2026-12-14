<div align="center">

<p>
  <b>English</b> · <a href="README.zh-CN.md">简体中文</a>
</p>

<img src="Assets/logo.png" width="112" alt="mac-sir">

# mac-sir

**Turn an Apple TV Siri Remote (A1962) into a remote control for your Mac.**

Button mapping, a trackpad pointer, edge scrolling, gestures, and hold-to-talk that feeds the remote's microphone into system dictation — a small menu bar app.

<p>
  <a href="https://github.com/woaiCarlos/mac-sir/releases/latest"><img src="https://img.shields.io/github/v/release/woaiCarlos/mac-sir?style=flat-square&label=release" alt="Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/woaiCarlos/mac-sir?style=flat-square" alt="License"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-blue?style=flat-square" alt="macOS 13+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-lightgrey?style=flat-square" alt="arm64">
  <a href="https://github.com/woaiCarlos/mac-sir/releases"><img src="https://img.shields.io/github/downloads/woaiCarlos/mac-sir/total?style=flat-square" alt="Downloads"></a>
</p>

<img src="Assets/screenshot.png" width="900" alt="mac-sir settings window">

</div>

---

## Features

| Feature | What it does |
|---|---|
| Button mapping | Map each of the 16 buttons to a key press, a mouse button, a shortcut, a text snippet, an AppleScript, a system action, or launching an app |
| Trackpad pointer | The cursor moves as soon as a finger rests on the surface — no press needed. Speed, dead zone, curve and axis are adjustable |
| Click and drag | Tap for left click, press and hold to drag; middle and right click can be bound to any button |
| Edge scrolling | A narrow strip on one side of the surface becomes a scroll wheel with momentum; side, width and handedness are configurable |
| Gestures | Long press, double tap and two-button combos, each with its own action |
| Per-app profiles | Mapping sets switch automatically when the frontmost app changes |
| Voice input | Hold Siri and speak: the remote's microphone audio goes into system dictation and the text lands in the focused field |
| Battery and connection island | Reads the BLE battery service; a material capsule (model + charge) pops up when the remote connects and dismisses after a few seconds |
| Permissions panel | Input Monitoring / Accessibility / Bluetooth status at a glance, with one-click jumps to System Settings |
| Diagnostics | Packet capture, button learning and connection log, for working out why a button does nothing |

## Supported hardware

| | |
|---|---|
| Remote | Apple TV Siri Remote, 1st and 2nd generation (**A1962**, PID `0x0266` / `0x026D`) |
| System | macOS 13 Ventura or later |
| Architecture | Release builds are Apple Silicon (arm64); Intel Macs can build from source |

> Newer remotes such as A2854 and A2540 use a different input report format and are **not supported**.

## Install

1. Download `mac-sir-1.0.0.zip` from [Releases](https://github.com/woaiCarlos/mac-sir/releases/latest)
2. Unzip it and drag `mac-sir.app` into Applications
3. First launch: **right-click** the icon in Finder and choose Open

Or clear the quarantine flag from Terminal first:

```bash
xattr -dr com.apple.quarantine /Applications/mac-sir.app
open /Applications/mac-sir.app
```

**Why macOS pushes back**: the release build is ad-hoc signed — no Apple Developer certificate, no notarization. It needs no network access and uploads nothing; this repository is the entire source.

### First run

Once the menu bar icon appears, grant these permissions as prompted:

| Permission | Used for | Required |
|---|---|---|
| Input Monitoring | Reading HID reports from the remote | Yes |
| Accessibility | Injecting key and mouse events | Yes |
| Bluetooth | Reading battery level | No |
| Microphone / Speech Recognition | Voice input | No |

If nothing responds after granting them, quit and reopen the app — Input Monitoring approval only takes effect when the process starts.

## Usage

1. Pair the remote in System Settings → Bluetooth
2. Menu bar icon → Open Settings; tune speed on the Pointer tab and edit buttons on the Mapping tab
3. To change what a button does, click its action on the Mapping tab and pick a type (key / mouse / shortcut / text / script / system action / app)
4. If you do not know a button's usage code, use Button Learning on the Diagnostics tab: press it once and the raw usage is printed

Every section of the settings window has its own switch, and only the basics are on by default.

## Build from source

You need macOS 13+ and the Xcode command line tools (Swift 5.9+). No Xcode project is required.

```bash
git clone https://github.com/woaiCarlos/mac-sir.git
cd mac-sir
swift build -c release
```

To produce a `.app` bundle:

```bash
scripts/build-app.sh
open dist/mac-sir.app
```

The script signs ad-hoc by default. To use a signing identity already on your machine, so that Accessibility and Input Monitoring grants survive a rebuild:

```bash
A1962_SIGN_IDENTITY="your local signing identity" scripts/build-app.sh
```

The repository contains no keychains or certificates.

### Self-test

```bash
swift run -c release remote-selftest
```

Covers HID report decoding, pointer filtering, gesture detection, action mapping, config migration and other pure logic. On success the last line is `all N checks passed`.

## Optional components

### Virtual microphone (required for voice input)

```bash
scripts/build-driver.sh            # builds dist/A1962Audio.driver
sudo scripts/install-driver.sh     # installs into /Library/Audio/Plug-Ins/HAL
sudo scripts/uninstall-driver.sh   # removes it
```

Once installed, a new audio input device appears and the Voice tab can point system dictation at it. Without it, voice input falls back to the Mac's built-in microphone.

### HCI capture daemon (debugging only)

```bash
sudo scripts/install-hci-daemon.sh
sudo scripts/uninstall-hci-daemon.sh
```

Calls Apple's `packetlogger` as root on demand and hands Bluetooth packets to the app's capture panel over `/var/run/mac-sir/hci.sock`. Everything else works without it.

## Command line

`remote-cli` validates the pipeline without starting the UI:

```bash
remote-cli                 # listen and print button and touch events
remote-cli --learn         # print the raw usage of each press, for building mappings
remote-cli --probe-hid     # print raw HID reports from the remote
remote-cli --battery 8     # read the battery for 8 seconds
remote-cli --seconds 60    # exit after 60 seconds
```

Full options are listed at the top of [`Sources/RemoteCLI/main.swift`](Sources/RemoteCLI/main.swift).

## FAQ

**"Apple cannot verify" / the app will not open**

Expected for an un-notarized build. Right-click → Open, or go to System Settings → Privacy & Security and click "Open Anyway". The `xattr` command above works too.

**Permissions are granted but nothing happens**

Quit the app and open it again. Input Monitoring approval is read only when the process starts. Check that both entries on the Permissions tab show as granted.

**The remote will not connect**

Pair it in Bluetooth settings and confirm it is connected, then select it under Device in the menu bar panel. macOS HID and this app both read the A1962, so do not run two capture tools at the same time.

**No audio on voice input**

Install the virtual microphone first (see above), then check that the Voice tab reports the device as ready.

**Permission prompts again after an update**

With ad-hoc signing the cdhash changes on every rebuild, so macOS treats it as a new app. Build with a fixed identity (`A1962_SIGN_IDENTITY`) and that stops.

**Do other Apple TV remotes work?**

No. Only the A1962 generation is supported.

## Star History

<a href="https://star-history.com/#woaiCarlos/mac-sir&Date">
  <img src="https://api.star-history.com/svg?repos=woaiCarlos/mac-sir&type=Date" alt="Star History Chart" width="620">
</a>

## License

[MIT](LICENSE).

Apple TV and Siri Remote are trademarks of Apple Inc. This project is not affiliated with or endorsed by Apple.
