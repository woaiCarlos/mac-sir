import Foundation
import Combine

/// What the app is currently doing, for the user interface.
///
/// The status is updated from the event handlers of the input sources and
/// read by the menu bar panel and the settings window.
///
/// The touch surface reports about eighty frames a second.  Publishing every
/// frame would repaint the whole settings window eighty times a second while
/// the finger moves - which is exactly when the user steers the pointer with
/// the remote - so the frames are collected and published at most
/// `touchPublishInterval` apart.
public final class RemoteStatus: ObservableObject {

    /// True while the remote is connected.
    @Published public var isConnected: Bool = false

    /// Name of the connected remote, when it is known.
    @Published public var deviceName: String = ""

    /// Product id of the connected remote.
    @Published public var productID: Int?

    /// The last button that was pressed.
    @Published public var lastButton: RemoteButton?

    /// The last touch frame of the surface, as the interface sees it.
    @Published public private(set) var lastTouch: TouchFrame?

    /// How many touch frames have been received.
    @Published public private(set) var touchCount: Int = 0

    /// How many button events have been received.
    @Published public var buttonCount: Int = 0

    /// True once a vendor (touch) report has been received.
    @Published public private(set) var vendorStreamActive: Bool = false

    /// Which route delivered the touch reports.
    public enum TouchRoute: String {
        case none = "未收到"
        case hid = "HID 厂商报告"
        case hci = "HCI 抓包"

        public var title: String { rawValue }
    }

    /// The route the touch reports arrive over.
    @Published public private(set) var touchRoute: TouchRoute = .none

    /// True when the app is connected to the privileged capture daemon.
    @Published public var captureDaemonConnected: Bool = false

    /// The last battery reading of the remote, when the user asked for it.
    @Published public var battery: RemoteBatteryReading?

    /// Every A1962 that is currently visible, whether or not it is the one
    /// the user picked.
    @Published public var availableDevices: [RemoteDeviceIdentity] = []

    /// The state the capture daemon reports about its capture tool.
    ///
    /// A connected socket does not prove that the capture works - the daemon
    /// accepts connections even when its packetlogger failed to start - so
    /// the daemon writes a status file that the app reads.
    @Published public var captureStatus: HCIDaemonStatus?

    public init() {}

    /// The last events, newest first - shown by the diagnostics tab.
    @Published public private(set) var recentEvents: [String] = []

    /// How many events are kept in the log.
    public static let eventLogLimit = 60

    /// How long the touch frames have to stop before the collected state is
    /// published.
    ///
    /// A publish while the finger moves makes every page that observes the
    /// status re-evaluate its body, and the buttons of those pages restart
    /// their press animation; the window then lays itself out on every display
    /// cycle.  The touch frames are handled on the main thread, so that costs
    /// the pointer exactly the time it needs.  Publishing only once the frames
    /// pause keeps the interface live and leaves the main thread alone while
    /// the pointer moves.
    public static let touchPublishInterval: TimeInterval = 0.3

    /// How often a line about a pressed contact goes into the event log.
    public static let touchLogInterval: TimeInterval = 0.5

    /// What the touch frames added since the last publish.
    private let touchLock = NSLock()
    private var pendingTouch: TouchFrame?
    private var pendingTouches = 0
    private var pendingRoute: TouchRoute?
    private var publishGeneration = 0
    private var lastTouchLog: TimeInterval = 0
    /// The moment the collected frames have to be published.
    private var publishDeadline = DispatchTime.now()
    /// The generation the armed publish belongs to.  A frame that arrives
    /// after the publish was armed moves its deadline.
    private var armedGeneration = 0
    /// Whether a publish is armed.
    private var publishArmed = false
    /// The one work item that publishes the collected frames.
    private var publishWork: DispatchWorkItem?

    /// Records a button event.
    public func note(button: RemoteButton) {
        lastButton = button
        buttonCount += 1
        append(L("按键 %@", button.title))
    }

    /// Records a touch frame.
    ///
    /// Cheap on purpose: it only remembers the frame and pushes the publish
    /// further out.  Nothing the interface reads changes here -
    /// `publishTouch()` does that, and only once the frames have stopped for
    /// `touchPublishInterval`.
    public func note(touch frame: TouchFrame, route: TouchRoute) {
        touchLock.lock()
        pendingTouch = frame
        pendingTouches += 1
        pendingRoute = route
        publishGeneration += 1
        let generation = publishGeneration
        // The frames of a batch are published a touchPublishInterval
        // after the last of them arrived.
        publishDeadline = DispatchTime.now() + Self.touchPublishInterval
        let needsArming = !publishArmed
        if needsArming {
            publishArmed = true
            armedGeneration = generation
        }
        touchLock.unlock()

        // The publish is armed once for the whole batch: the frames that
        // arrive in the meantime only move its deadline, so the main queue
        // sees one publish and not one per frame.
        if needsArming { armPublish() }
    }

    /// Schedules the publish of the collected frames.
    ///
    /// One work item is reused for every batch: it is armed again for the
    /// deadline of the newest frame instead of a new timer being started
    /// for every frame.
    private func armPublish() {
        // The submission runs on the main queue, so the work item is
        // never handed to the queue while it is running.
        DispatchQueue.main.async { [weak self] in self?.submitPublish() }
    }

    /// Hands the work item to the main queue for the deadline of the
    /// newest frame.
    private func submitPublish() {
        touchLock.lock()
        let deadline = publishDeadline
        let work = workItemLocked()
        touchLock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.remaining(until: deadline),
                                     execute: work)
    }

    /// The one work item that publishes the collected frames.
    ///
    /// The lock has to be held.
    private func workItemLocked() -> DispatchWorkItem {
        if let existing = publishWork { return existing }
        let made = DispatchWorkItem { [weak self] in self?.publishWhenDue() }
        publishWork = made
        return made
    }

    /// Publishes the collected frames when the frames have stopped.
    private func publishWhenDue() {
        touchLock.lock()
        let generation = publishGeneration
        let armed = armedGeneration
        let deadline = publishDeadline
        let isArmed = publishArmed
        touchLock.unlock()
        guard isArmed else { return }

        // A frame arrived after the publish was armed: it moved the
        // deadline, so the publish waits for the frames to stop.
        guard generation == armed, DispatchTime.now() >= deadline else {
            rearmPublish()
            return
        }
        touchLock.lock()
        // A frame that arrived while the publish was decided moves the
        // deadline as well: the publish waits for it.
        if publishGeneration != generation {
            touchLock.unlock()
            rearmPublish()
            return
        }
        publishArmed = false
        touchLock.unlock()
        publishTouch()
    }

    /// Arms the publish again for the deadline the newest frame asks for.
    private func rearmPublish() {
        touchLock.lock()
        guard publishArmed else {
            touchLock.unlock()
            return
        }
        armedGeneration = publishGeneration
        touchLock.unlock()
        // The arming waits for the next turn of the main queue, so the
        // work item is not submitted while it is running.
        DispatchQueue.main.async { [weak self] in self?.submitPublish() }
    }

    /// The time left until the deadline, never below zero.
    private static func remaining(until deadline: DispatchTime) -> TimeInterval {
        let left = Int64(bitPattern: deadline.uptimeNanoseconds)
            - Int64(bitPattern: DispatchTime.now().uptimeNanoseconds)
        return max(0, Double(left) / 1_000_000_000)
    }

    /// Publishes what the touch frames added since the last call.
    ///
    /// The scheduled publish calls this; the self check calls it directly,
    /// because a command line tool has no run loop to fire the schedule.
    public func publishTouch() {
        touchLock.lock()
        let frame = pendingTouch
        let touches = pendingTouches
        let route = pendingRoute
        pendingTouch = nil
        pendingTouches = 0
        pendingRoute = nil
        // The collected frames are published: the next frame arms a new
        // publish of its own.
        publishArmed = false
        touchLock.unlock()

        guard let frame, touches > 0 else { return }
        lastTouch = frame
        touchCount += touches
        if let route {
            touchRoute = route
            if route != .none { vendorStreamActive = true }
        }
        // One line per half second of a pressed contact is enough for a log
        // the user reads; a line per frame would only push everything else
        // out of it.
        let now = ProcessInfo.processInfo.systemUptime
        guard frame.isPressed, let contact = frame.contacts.first,
              now - lastTouchLog >= Self.touchLogInterval else { return }
        lastTouchLog = now
        append(String(format: "触摸 (%.3f, %.3f) id=%d",
                      contact.horizontal, contact.vertical, contact.contactID))
    }

    /// Adds a line to the event log.
    public func append(_ line: String) {
        recentEvents.insert(line, at: 0)
        if recentEvents.count > Self.eventLogLimit {
            recentEvents.removeLast(recentEvents.count - Self.eventLogLimit)
        }
    }

    /// The touch coordinates as a point, for the indicator of the panel.
    public var touchPoint: (x: Double, y: Double)? {
        guard let contact = lastTouch?.primary else { return nil }
        return (contact.horizontal, contact.vertical)
    }
}
