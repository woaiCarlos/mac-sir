import Foundation
import RemoteCore

/// The two privileged installers of the app: what they need, and the command
/// they run as root.
///
/// Both used to live inside the view that offered the button.  Every install
/// now starts on the permissions page, so the two pieces live here once and
/// the page uses both.
enum HCIDaemonInstaller {

    /// The three files the installer needs, all of them inside the app.
    static func files() -> (script: URL, daemon: URL, plist: URL)? {
        guard let resources = Bundle.main.resourceURL else { return nil }
        let script = resources.appendingPathComponent("install-hci-daemon.sh")
        let daemon = resources.appendingPathComponent("mac-sir-hci-daemon")
        let plist = resources.appendingPathComponent("com.mac-sir.hci.plist")
        let manager = FileManager.default
        guard manager.isExecutableFile(atPath: daemon.path),
              manager.fileExists(atPath: script.path),
              manager.fileExists(atPath: plist.path) else { return nil }
        return (script, daemon, plist)
    }

    /// How long the answer of `installStateCached()` is reused: the page
    /// asks again on every repaint, and the answer reads two files.
    static let installStateCacheLifetime: TimeInterval = 2.0
    private static var installStateCache: (date: Date, value: HCIDaemonInstall.State)?
    private static let installStateLock = NSLock()

    /// Whether the daemon on disk is the one this app ships, read at most
    /// every `installStateCacheLifetime`.
    static func installStateCached(now: Date = Date()) -> HCIDaemonInstall.State {
        installStateLock.lock()
        defer { installStateLock.unlock() }
        if let cached = installStateCache,
           now.timeIntervalSince(cached.date) < installStateCacheLifetime {
            return cached.value
        }
        let value = HCIDaemonInstall.state(bundled: files()?.daemon)
        installStateCache = (now, value)
        return value
    }

    /// Forgets the cached state, so the next read asks the disk again.
    static func invalidateInstallState() {
        installStateLock.lock()
        installStateCache = nil
        installStateLock.unlock()
    }

    /// The command that installs the daemon; it runs as root.
    static func command(_ files: (script: URL, daemon: URL, plist: URL)) -> String {
        "/bin/bash " + PrivilegedInstall.shellQuote(files.script.path)
            + " " + PrivilegedInstall.shellQuote(files.daemon.path)
            + " " + PrivilegedInstall.shellQuote(files.plist.path)
    }
}

/// The virtual microphone plug-in: where it has to live, where the app finds
/// it, and the command that installs it.
enum VirtualMicrophoneInstaller {

    /// Where the plug-in has to live for coreaudiod to load it.
    static let destination = "/Library/Audio/Plug-Ins/HAL/A1962Audio.driver"

    /// The plug-in the app installs: inside the app, or next to it.
    static func driverBundle() -> URL? {
        let marker = "Contents/MacOS/A1962Audio"
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("A1962Audio.driver"))
        }
        candidates.append(Bundle.main.bundleURL
            .deletingLastPathComponent()
            .appendingPathComponent("A1962Audio.driver"))
        return candidates.first {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent(marker).path)
        }
    }

    /// The shell command that installs the plug-in; it runs as root.
    ///
    /// Every step says what it does before it does it: the log tail is
    /// all the user gets when the chain breaks, so the tail has to name
    /// the step that failed.
    static func command(source: URL) -> String {
        let destination = Self.destination
        var steps: [String] = []
        steps.append(Self.step("creating the plug-in folder",
                               "/bin/mkdir -p " + PrivilegedInstall.shellQuote("/Library/Audio/Plug-Ins/HAL")))
        steps.append(Self.step("removing the old plug-in",
                               "/bin/rm -rf " + PrivilegedInstall.shellQuote(destination)))
        steps.append(Self.step("copying the driver",
                               "/bin/cp -R " + PrivilegedInstall.shellQuote(source.path) + " "
                               + PrivilegedInstall.shellQuote(destination)))
        steps.append(Self.step("setting the owner",
                               "/usr/sbin/chown -R root:wheel " + PrivilegedInstall.shellQuote(destination)))
        steps.append(Self.step("setting the permissions",
                               "/bin/chmod 755 " + PrivilegedInstall.shellQuote(destination)
                               + " " + PrivilegedInstall.shellQuote(destination + "/Contents")
                               + " " + PrivilegedInstall.shellQuote(destination + "/Contents/MacOS")))
        steps.append(Self.step("restarting coreaudiod",
                               "/bin/launchctl kickstart -kp system/com.apple.audio.coreaudiod"))
        return steps.joined(separator: " && ")
    }

    /// One step of the chain: what it does, and then what it does.
    ///
    /// The echo goes into the log file, and the log tail is what the user
    /// sees when the chain breaks.
    private static func step(_ name: String, _ command: String) -> String {
        "echo " + PrivilegedInstall.shellQuote(name) + " && " + command
    }
}
