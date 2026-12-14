import Foundation

/// What has to happen when the Mac wakes from sleep.
///
/// After a sleep the remote often stops streaming until the input-enable
/// feature report is written again, and everything the app built from the
/// stream before the sleep is stale: a button that was held would fire, a
/// drag would stay pressed, the pointer would jump to a stale position and a
/// voice session would stay open.  The reference keeps a
/// `RemoteWakeRecoveryState`; the steps below are our reading of it.
public enum WakeRecovery {

    public enum Step: String, Sendable, Equatable, CaseIterable {
        /// A button that was held when the Mac went to sleep must not fire.
        case resetGestures
        /// A drag must not stay pressed.
        case releaseDrag
        /// The pointer must not jump to a stale position.
        case resetPointer
        /// An open voice session must not stay open.
        case resetVoice
        /// The input-enable report has to be written again.
        case enableInputStream
    }

    /// The steps in the order they run: the stale state goes first, the
    /// enable report last.
    public static let plan: [Step] = [.resetGestures,
                                      .releaseDrag,
                                      .resetPointer,
                                      .resetVoice,
                                      .enableInputStream]

    /// The delays of the reference's retries.
    ///
    /// `the wake recovery` stops the device and then starts
    /// it again once per delay, because the remote often needs more than one
    /// attempt to come back; each attempt checks a generation counter, so a
    /// newer wake cancels the older attempts.
    public static let retryDelays: [TimeInterval] = [0.35, 1.0, 2.0, 4.0]

    /// The reference does not start a second recovery within a second of the
    /// first one.
    public static let minimumInterval: TimeInterval = 1.0

    /// Whether a recovery may start now.
    public static func shouldStart(now: TimeInterval, last: TimeInterval?) -> Bool {
        guard let last else { return true }
        return now - last >= minimumInterval
    }

    /// The delays of the enable attempts of one wake: none without a remote.
    public static func attempts(isConnected: Bool) -> [TimeInterval] {
        isConnected ? retryDelays : []
    }

    /// The steps for one wake.  Without a connected remote there is nothing
    /// to enable, but the stale state is still dropped.
    public static func steps(isConnected: Bool) -> [Step] {
        isConnected ? plan : plan.filter { $0 != .enableInputStream }
    }
}
