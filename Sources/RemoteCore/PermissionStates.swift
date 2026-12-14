import Combine
import Foundation

/// The two permission states of the app as one observable value.
///
/// Nothing in here asks the system on its own: whatever shows the states
/// says when it is on screen, and the states are read then.  A view that is
/// hidden - a settings page that is not the selected tab, a window that is
/// closed - reads the last answer and asks nothing, which is the point: the
/// system query costs about twelve milliseconds and used to run every five
/// seconds for as long as a page had been built.
public final class PermissionStates: ObservableObject {

    /// The states the app reads.
    public static let shared = PermissionStates()

    /// Whether the remote may be read (Input Monitoring).
    @Published public private(set) var inputMonitoring: Bool
    /// Whether events may be injected (Accessibility).
    @Published public private(set) var accessibility: Bool

    /// - Parameter states: what the system answers; the tests pass their own.
    public init(states: (inputMonitoring: Bool, accessibility: Bool)? = nil) {
        let snapshot = states ?? Permissions.snapshot()
        inputMonitoring = snapshot.inputMonitoring
        accessibility = snapshot.accessibility
    }

    /// Reads both states again.
    ///
    /// Only a change is published, so a refresh that finds the same answers
    /// repaints nothing.
    public func refresh() {
        let snapshot = Permissions.snapshot()
        if snapshot.inputMonitoring != inputMonitoring { inputMonitoring = snapshot.inputMonitoring }
        if snapshot.accessibility != accessibility { accessibility = snapshot.accessibility }
    }
}