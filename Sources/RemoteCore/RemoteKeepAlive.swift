import Foundation

/// Keeps the remote's Bluetooth link up by writing to it every few seconds.
///
/// The reference keeps the A1962 awake by setting `InertialSensorState` on the
/// `AppleEmbeddedBluetoothSensors` service.
/// Measured on this machine on 2026-12-05: that neither stops the remote from
/// dropping its link nor leaves the touch registration alone, while a write every
/// ten seconds held the link for 15 minutes of complete idleness - without it the
/// remote disconnected after about four to five minutes.
///
/// The interval was 60 seconds from 2026-12-11, and that turned out to be too
/// long: the system log of 2026-12-14 shows the remote dropping its link 45
/// and 51 seconds after a ping, both times just before the next one was due,
/// and the Mac reconnecting it a moment later.  30 seconds leaves a margin of
/// 15 to 20 seconds; the write is small, and the battery of that day still
/// read 38% with the 60 second interval.
public enum RemoteKeepAlivePolicy {

    /// How often the remote is written to while the keep awake is on.
    public static let interval: Double = 30

    /// Whether the remote has to be kept awake.
    public static func isRequested(settingEnabled: Bool,
                                   hasStopped: Bool,
                                   connectedProductIDs: [Int],
                                   screenIsAwake: Bool) -> Bool {
        settingEnabled
            && !hasStopped
            && screenIsAwake
            && connectedProductIDs.contains(Int(RemoteSensorKeepAwakePolicy.supportedProductID))
    }
}

/// Pings the remote on a schedule.
///
/// Every ping writes to the remote and schedules the next one; a stop bumps a
/// generation so a ping that is already scheduled does nothing.
public final class RemoteKeepAliveController {

    public typealias Writer = () -> Void
    public typealias Scheduler = (Double, @escaping () -> Void) -> Void

    /// True while pings are scheduled.
    public private(set) var isRunning = false
    /// How many pings went out since the last start.
    public private(set) var pingCount = 0

    private let writer: Writer
    private let scheduler: Scheduler
    private var generation = 0

    public init(writer: @escaping Writer,
                scheduler: @escaping Scheduler = { delay, work in
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                }) {
        self.writer = writer
        self.scheduler = scheduler
    }

    /// Starts pinging; a pending ping of an older round is dropped.
    public func start() {
        generation += 1
        let round = generation
        isRunning = true
        pingCount = 0
        schedule(round: round)
    }

    /// Stops pinging; a pending ping does nothing.
    public func stop() {
        generation += 1
        isRunning = false
    }

    private func schedule(round: Int) {
        scheduler(RemoteKeepAlivePolicy.interval) { [weak self] in
            guard let self, self.generation == round, self.isRunning else { return }
            self.pingCount += 1
            self.writer()
            self.schedule(round: round)
        }
    }
}
