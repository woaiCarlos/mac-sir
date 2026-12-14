import Foundation

/// Which of the two touch routes is followed.
///
/// The same frame can arrive twice: once through the vendor HID source and once
/// through the privileged capture.  The HID route is the one the reference uses
/// and the one with the least latency - the capture has to reassemble L2CAP
/// fragments - so it wins whenever it is delivering.  The capture only fills in
/// while the HID route is silent, which is what keeps the pointer usable when the
/// vendor registration is gone.
public enum TouchRouteKind: Sendable, Equatable {
    /// The vendor HID collection of the remote.
    case hid
    /// The privileged Bluetooth capture.
    case capture
}

/// Decides which route delivers the frames the pointer follows.
public struct TouchRouteArbiter {

    /// How long the HID route has to be silent before the capture is followed.
    public static let hidPreferenceWindow: TimeInterval = 0.25

    private var lastHID: TimeInterval = 0

    public init() {}

    /// Whether a frame that arrived through `route` at `time` is followed.
    public mutating func accepts(_ route: TouchRouteKind, at time: TimeInterval) -> Bool {
        switch route {
        case .hid:
            lastHID = time
            return true
        case .capture:
            // The capture is the fallback: it only counts while the HID route
            // has been silent for longer than the window.
            guard lastHID > 0, time - lastHID < Self.hidPreferenceWindow else { return true }
            return false
        }
    }

    /// Forgets what the HID route delivered.
    public mutating func reset() {
        lastHID = 0
    }
}
