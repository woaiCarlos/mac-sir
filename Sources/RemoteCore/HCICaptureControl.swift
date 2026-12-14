import Foundation

/// The commands a client of the capture daemon may send.
///
/// The daemon runs as root and stays up; what it starts and stops is Apple's
/// packetlogger, because that tool is what slows the Bluetooth controller
/// down.  A client says whether it needs the capture right now, over the same
/// socket the packets come back on.
public enum HCICaptureCommand: String, Sendable, Equatable, CaseIterable {
    case on = "capture on"
    case off = "capture off"

    /// The command as it goes on the wire: one line of UTF-8.
    public var line: String { rawValue + "\n" }

    /// Reads one line.  Anything else is not a command.
    public static func parse(_ line: String) -> HCICaptureCommand? {
        HCICaptureCommand(rawValue: line.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Who wants the capture, and whether the daemon has been told about it at all.
///
/// The daemon starts in the mode of the versions before on-demand capture: it
/// captures as soon as it is up.  The first command of any client moves it
/// into the managed mode, where the capture tool only runs while somebody
/// wants it - so an old app, which never sends a command, keeps what it had.
public final class HCICaptureLeaseRegistry {

    private let lock = NSLock()
    private var wants: [Int32: Bool] = [:]
    private var managed = false

    public init() {}

    /// A client connected.  It wants nothing until it says so.
    public func connect(_ client: Int32) {
        lock.lock()
        wants[client] = false
        lock.unlock()
    }

    /// A client went away: whatever it wanted is gone with it.
    public func disconnect(_ client: Int32) {
        lock.lock()
        wants[client] = nil
        lock.unlock()
    }

    /// Applies a command of a client and says whether the capture tool has to
    /// run now.  A command of a client that is not connected changes nothing.
    @discardableResult
    public func apply(_ command: HCICaptureCommand, from client: Int32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard wants[client] != nil else { return shouldRunLocked() }
        managed = true
        wants[client] = (command == .on)
        return shouldRunLocked()
    }

    /// Whether any client has ever sent a command.
    public var isManaged: Bool {
        lock.lock()
        defer { lock.unlock() }
        return managed
    }

    /// Whether the capture tool has to run.
    public var shouldRun: Bool {
        lock.lock()
        defer { lock.unlock() }
        return shouldRunLocked()
    }

    /// How many clients are connected.
    public var clientCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return wants.count
    }

    /// How many of them want the capture.
    public var wantingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return wants.values.filter { $0 }.count
    }

    private func shouldRunLocked() -> Bool {
        !managed || wants.values.contains(true)
    }
}
