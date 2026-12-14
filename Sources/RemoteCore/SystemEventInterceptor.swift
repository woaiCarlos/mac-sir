import AppKit
import CoreGraphics
import Foundation

/// Swallows the system events the keys of the remote trigger themselves.
///
/// The volume and play keys of the remote are HID keys macOS acts on by
/// itself.  With the mapping of the app injecting the same action a second
/// time, volume moves two steps and play / pause toggles twice.  The
/// interceptor runs an event tap and drops exactly those events;
/// `SystemEventRouter` holds the rule.  It always runs: the A1962 has no
/// power key, so nothing here ever touches the power button of the Mac.
///
/// The tap is created the way the reference implementation creates it: at the
/// session, inserted at the head, active (so it may discard events), watching
/// key down, key up and system defined events.  A tap that is not permitted
/// to watch key events still gets the system defined bit, which is the one
/// that carries the media keys.
public final class SystemEventInterceptor: @unchecked Sendable {

    /// `NX_SYSDEFINED` - not a case of `CGEventType`, so it is compared by
    /// its raw value.
    public static let systemDefinedEventType: UInt32 = 14

    /// How long a failed attempt to create the tap is left alone.  Creating
    /// it needs the permissions of the app, and asking again every tick would
    /// only fill the log.
    public static let retryInterval: TimeInterval = 5

    private let lock = NSLock()
    private var router = SystemEventRouter()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var failure: String?
    /// The failure that was reported last, so a tap that stays refused does
    /// not write the same line into the log again and again.
    private var reportedFailure: String?
    private var lastAttempt: TimeInterval = -1000
    private var suppressed = 0

    /// Called for every swallowed event, with a short description of it.
    public var onSuppress: (@Sendable (String) -> Void)?
    /// Called when the tap starts, stops or fails to start.
    public var onLog: (@Sendable (String) -> Void)?

    public init() {}

    /// Removes the tap when the interceptor goes away.
    ///
    /// The tap holds this object as its unretained reference, so a tap that
    /// is left behind would call into an object that is gone.  `stop()` is
    /// idempotent: it does nothing when the tap was never created and does
    /// nothing the second time.
    deinit {
        stop()
    }

    /// Whether the tap is installed right now.
    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return tap != nil
    }

    /// How many system events the tap has swallowed.
    public var suppressedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return suppressed
    }

    /// Why the tap could not be created, when the last attempt failed.
    public var lastFailure: String? {
        lock.lock()
        defer { lock.unlock() }
        return failure
    }

    /// Makes sure the tap runs, and tries again while macOS refuses it.
    @discardableResult
    public func apply(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        lock.lock()
        let running = tap != nil
        let due = now - lastAttempt >= Self.retryInterval
        if !running, due { lastAttempt = now }
        lock.unlock()

        if !running, due {
            let started = start()
            let reason = lastFailure
            lock.lock()
            let alreadyReported = reportedFailure == reason
            if !started { reportedFailure = reason }
            lock.unlock()
            if started {
                onLog?("event tap started")
            } else if !alreadyReported {
                onLog?("event tap failed: \(reason ?? "unknown")")
            }
        }
        return isRunning
    }

    /// Enables the tap again after the system switched it off, and creates it
    /// when it is wanted but gone.
    ///
    /// A wake from sleep is the case the reference implementation handles the
    /// same way (`observeWake` → `reenable`).
    public func reenable() {
        lock.lock()
        let port = tap
        lock.unlock()
        if let port {
            CGEvent.tapEnable(tap: port, enable: true)
        } else {
            _ = start()
        }
    }

    /// Remembers that the remote reported a button.
    public func note(button: RemoteButton, at time: TimeInterval) {
        lock.lock()
        router.note(button: button, at: time)
        lock.unlock()
    }

    /// Forgets every button, for a remote that went away.
    public func reset() {
        lock.lock()
        router.reset()
        lock.unlock()
    }

    /// Installs the tap.  Returns false when macOS refuses it.
    @discardableResult
    public func start() -> Bool {
        lock.lock()
        if tap != nil {
            lock.unlock()
            return true
        }
        lock.unlock()

        let mask: CGEventMask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)
            | (CGEventMask(1) << Self.systemDefinedEventType)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                           place: .headInsertEventTap,
                                           options: .defaultTap,
                                           eventsOfInterest: mask,
                                           callback: Self.callback,
                                           userInfo: refcon) else {
            lock.lock()
            failure = L("CGEventTapCreate 返回空（需要「输入监控」与「辅助功能」授权）")
            lock.unlock()
            return false
        }
        guard let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            // The port was never enabled and never added to a run loop, but
            // it is registered with the system; invalidating it releases it
            // instead of leaking one tap per attempt.
            CFMachPortInvalidate(port)
            lock.lock()
            failure = L("CFMachPortCreateRunLoopSource 失败")
            lock.unlock()
            return false
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, CFRunLoopMode.commonModes)
        CGEvent.tapEnable(tap: port, enable: true)

        lock.lock()
        tap = port
        source = runLoopSource
        failure = nil
        reportedFailure = nil
        lock.unlock()
        return true
    }

    /// Removes the tap.
    public func stop() {
        lock.lock()
        let port = tap
        let runLoopSource = source
        tap = nil
        source = nil
        lock.unlock()

        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, CFRunLoopMode.commonModes)
        }
        CFMachPortInvalidate(port)
    }

    // MARK: - The tap callback

    private static let callback: CGEventTapCallBack = { _, type, event, refcon in
        guard let refcon else { return nil }
        let interceptor = Unmanaged<SystemEventInterceptor>.fromOpaque(refcon).takeUnretainedValue()
        return interceptor.handle(type: type, event: event)
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // macOS switches a tap off when its callback was too slow or when
        // the user typed; without this it would stay dead until the next
        // start.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock()
            let port = tap
            lock.unlock()
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            return nil
        }

        guard let description = Self.describe(type: type, event: event) else {
            return Unmanaged.passUnretained(event)
        }
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let suppress = router.shouldSuppress(description, now: now)
        if suppress { suppressed += 1 }
        lock.unlock()

        guard suppress else { return Unmanaged.passUnretained(event) }
        onSuppress?(Self.summary(of: description))
        return nil
    }

    /// Turns a tapped event into the description the router works with.
    ///
    /// Returns nil for every event type the router has no rule for, so those
    /// events pass without a decision.
    public static func describe(type: CGEventType, event: CGEvent) -> SystemEventDescription? {
        let userData = event.getIntegerValueField(.eventSourceUserData)
        switch type {
        case .keyDown:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            return SystemEventDescription(kind: .key(code: Int(code), pressed: true), userData: userData)
        case .keyUp:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            return SystemEventDescription(kind: .key(code: Int(code), pressed: false), userData: userData)
        default:
            guard type.rawValue == systemDefinedEventType else { return nil }
            guard let nsEvent = NSEvent(cgEvent: event) else { return nil }
            let subtype = Int(nsEvent.subtype.rawValue)
            return SystemEventDescription(kind: .systemDefined(subtype: subtype, data1: nsEvent.data1),
                                          userData: userData)
        }
    }

    /// A short description of a swallowed event, for the log.
    public static func summary(of event: SystemEventDescription) -> String {
        switch event.kind {
        case let .key(code, pressed):
            return "键盘键码 \(code) \(pressed ? "按下" : "松开")"
        case let .systemDefined(subtype, data1):
            let code = data1 >> 16
            if let key = SystemMediaKeyCode.mediaKey(forSystemDefinedCode: code) {
                return "媒体键「\(key.title)」"
            }
            return "系统事件 subtype=\(subtype) code=\(code)"
        }
    }
}
