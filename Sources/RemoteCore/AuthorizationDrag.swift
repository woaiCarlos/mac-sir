import Foundation

/// Which of the two system permissions a panel was opened for.
public enum AuthorizationKind: String, Sendable, Equatable {
    /// 输入监控
    case inputMonitoring
    /// 辅助功能
    case accessibility
}

/// Decides when the panel that offers the app for dragging has done its job.
///
/// The panel stays up while the permission it was opened for is still
/// missing.  It goes down the moment that permission turns up, and nothing
/// else takes it down.
public enum AuthorizationDrag {

    /// Whether the panel may go down.
    ///
    /// - Parameters:
    ///   - wasGranted: what the panel saw when it opened.
    ///   - isGranted: what the system says now.
    public static func shouldDismiss(wasGranted: Bool, isGranted: Bool) -> Bool {
        !wasGranted && isGranted
    }

    /// What the system says about one permission right now.
    ///
    /// The snapshot of Permissions is cached for five seconds, which is too
    /// long for a panel that has to react to the list the user just dropped
    /// the app into.
    public static func isGranted(_ kind: AuthorizationKind) -> Bool {
        switch kind {
        case .inputMonitoring: return Permissions.inputMonitoringGranted()
        case .accessibility: return Permissions.accessibilityTrusted()
        }
    }
}
