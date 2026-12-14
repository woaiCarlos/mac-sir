import Foundation

/// Whether the capture daemon on disk is the one this build ships.
///
/// The permissions page offers the install button only when it is needed: a
/// daemon that is already installed and already this build's needs nothing,
/// while a daemon that is missing - or another build - does.  The bytes are
/// what tells the two apart; the protocol version in the status file only
/// says whether the daemon that answers understands on-demand capture.
public enum HCIDaemonInstall {

    /// Where the install script puts the daemon.
    public static let installedDaemonPath = "/usr/local/libexec/mac-sir/mac-sir-hci-daemon"

    /// Where the install script puts the launch daemon.
    public static let installedPlistPath = "/Library/LaunchDaemons/com.mac-sir.hci.plist"

    /// What is on disk, against what this build would install.
    public enum State: Equatable, Sendable {

        /// Neither the daemon nor its launch daemon is there.
        case notInstalled

        /// The installed daemon is byte for byte the one this build ships.
        case current

        /// A daemon is installed, and it is not the one this build ships.
        case different

        /// A daemon is installed, but it could not be compared.
        case unknown

        /// Whether the install button has to be offered: nothing has to be
        /// installed for a daemon that is already this build's, and every
        /// other state is offered the button - a daemon that could not be
        /// compared included, because then nothing is known about it.
        public var needsInstall: Bool { self != .current }
    }

    /// Reads the two files and compares the daemon with the bundled one.
    ///
    /// The launch daemon has to be there as well: a binary without its
    /// launch daemon is not an installation.  The bytes are mapped rather
    /// than loaded, so the comparison costs about a millisecond.
    public static func state(installed: URL = URL(fileURLWithPath: installedDaemonPath),
                             plist: URL = URL(fileURLWithPath: installedPlistPath),
                             bundled: URL?) -> State {
        let manager = FileManager.default
        guard manager.fileExists(atPath: installed.path),
              manager.fileExists(atPath: plist.path) else { return .notInstalled }
        guard let bundled else { return .unknown }
        guard let installedData = try? Data(contentsOf: installed, options: .mappedIfSafe),
              let bundledData = try? Data(contentsOf: bundled, options: .mappedIfSafe) else {
            return .unknown
        }
        return installedData == bundledData ? .current : .different
    }
}
