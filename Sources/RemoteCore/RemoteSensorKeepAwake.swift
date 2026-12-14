import Combine
import Foundation
import IOKit

/// The reference's A1962 keep awake (`remote-a1962-keep-awake-enabled`), without the IOKit calls.
///
/// The reference never sends anything to the remote for this.  `atmo_sensor_state`
/// looks up the `AppleEmbeddedBluetoothSensors` service whose `VendorID`
/// is 76 and whose `ProductID` is, insists on exactly one match and sets the
/// registry property `InertialSensorState` to the string "on" or "off"
/// (`IORegistryEntrySetCFProperty`). `AppStore.updateA1962KeepAwake` only
/// asks for it when the switch is on, the app has not stopped and the selected connected
/// remote is a; `setSensorSuspended(!screenIsAwake)` suspends the sensor while the
/// screen sleeps.
public enum RemoteSensorKeepAwakePolicy {

    /// The IOKit class the reference matches on.
    public static let serviceClass = "AppleEmbeddedBluetoothSensors"

    /// The registry property it writes.
    public static let propertyName = "InertialSensorState"

    /// The two values of that property.
    public static let onValue = "on"
    public static let offValue = "off"

    /// Apple's vendor id, as the reference compares it (`0x4c`).
    public static let appleVendorID: Int32 = 76

    /// The only product the reference keeps awake: the second generation A1962.
    public static let supportedProductID: Int32 = 0x026D

    /// What `atmo_sensor_state` returns when no service matches (`kIOReturnNoDevice`).
    public static let noDevice = IOReturn(bitPattern: 0xe00002c0)

    /// What it returns when more than one service matches.
    public static let ambiguous = IOReturn(bitPattern: 0xe00002c5)

    /// The retry delays of `scheduleSensorRecovery`.
    public static let recoveryDelays: [Double] = [0.5, 1.0, 2.0, 4.0, 8.0]

    /// The value the property is set to.
    public static func value(on: Bool) -> String { on ? onValue : offValue }

    /// Whether the sensor has to be kept on.
    public static func isRequested(settingEnabled: Bool,
                                   hasStopped: Bool,
                                   connectedProductIDs: [Int],
                                   screenIsAwake: Bool) -> Bool {
        settingEnabled
            && !hasStopped
            && screenIsAwake
            && connectedProductIDs.contains(Int(supportedProductID))
    }

    /// What a write may go to.
    public enum ServiceSelection: Equatable, Sendable {
        /// Exactly one match, at this index of the candidates.
        case one(Int)
        /// No service of that class belongs to an A1962.
        case none
        /// More than one does; the reference refuses to write.
        case several(Int)
    }

    /// Picks the service the way `atmo_sensor_state` counts its matches.
    public static func selectService(_ candidates: [(vendorID: Int32, productID: Int32)]) -> ServiceSelection {
        let matches = candidates.indices.filter {
            candidates[$0].vendorID == appleVendorID && candidates[$0].productID == supportedProductID
        }
        switch matches.count {
        case 0: return .none
        case 1: return .one(matches[0])
        default: return .several(matches.count)
        }
    }

    /// The code `atmo_sensor_state` returns for a selection that is not a write.
    public static func result(for selection: ServiceSelection) -> IOReturn? {
        switch selection {
        case .one: return nil
        case .none: return noDevice
        case .several: return ambiguous
        }
    }
}

/// The IOKit side of the keep awake switch.
public enum RemoteSensorStateWriter {

    /// Sets `InertialSensorState` on the one A1962 sensor service.
    ///
    /// Mirrors `atmo_sensor_state`: the property is searched on the
    /// entry and its parents in the `IOService` plane, exactly one service may match,
    /// and the return value is the `IOReturn` of the write (or of the search).
    @discardableResult
    public static func setSensorState(_ on: Bool) -> IOReturn {
        let services = enumerate()
        defer { services.forEach { IOObjectRelease($0.service) } }
        let selection = RemoteSensorKeepAwakePolicy.selectService(services.map { ($0.vendorID, $0.productID) })
        if let code = RemoteSensorKeepAwakePolicy.result(for: selection) { return code }
        guard case let .one(index) = selection else { return RemoteSensorKeepAwakePolicy.noDevice }
        return IORegistryEntrySetCFProperty(services[index].service,
                                            RemoteSensorKeepAwakePolicy.propertyName as CFString,
                                            RemoteSensorKeepAwakePolicy.value(on: on) as CFString)
    }

    /// The current value of the property, when exactly one A1962 sensor service exists.
    public static func readSensorState() -> String? {
        let services = enumerate()
        defer { services.forEach { IOObjectRelease($0.service) } }
        let selection = RemoteSensorKeepAwakePolicy.selectService(services.map { ($0.vendorID, $0.productID) })
        guard case let .one(index) = selection else { return nil }
        guard let value = IORegistryEntryCreateCFProperty(services[index].service,
                                                          RemoteSensorKeepAwakePolicy.propertyName as CFString,
                                                          kCFAllocatorDefault,
                                                          0) else { return nil }
        return value.takeRetainedValue() as? String
    }

    /// Every service of the class with the ids that decide whether it is ours.
    public static func sensorServices() -> [(vendorID: Int32, productID: Int32)] {
        let services = enumerate()
        defer { services.forEach { IOObjectRelease($0.service) } }
        return services.map { (vendorID: $0.vendorID, productID: $0.productID) }
    }

    /// The services of the class, each retained for the caller.
    private static func enumerate() -> [(service: io_service_t, vendorID: Int32, productID: Int32)] {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching(RemoteSensorKeepAwakePolicy.serviceClass),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == kIOReturnSuccess else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        var result: [(service: io_service_t, vendorID: Int32, productID: Int32)] = []
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            result.append((service,
                           int32Property("VendorID", of: service) ?? -1,
                           int32Property("ProductID", of: service) ?? -1))
        }
        return result
    }

    /// A numeric property of an entry, searched on the entry and its parents.
    ///
    /// The reference reads it with `IORegistryEntrySearchCFProperty` and
    /// `CFNumberGetValue(..., kCFNumberSInt32Type)`; the result is a managed CF object
    /// (`CF_RETURNS_RETAINED`), so it must not be released by hand.
    private static func int32Property(_ name: String, of service: io_service_t) -> Int32? {
        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        guard let value = IORegistryEntrySearchCFProperty(service,
                                                          "IOService",
                                                          name as CFString,
                                                          kCFAllocatorDefault,
                                                          options),
              let number = value as? NSNumber else { return nil }
        return number.int32Value
    }
}

/// Applies the wanted sensor state with the reference's retry schedule.
///
/// `scheduleSensorRecovery` waits 0.5 / 1 / 2 / 4 / 8 seconds, five
/// attempts at most; `cancelSensorRecovery` bumps a generation so a
/// pending retry of an older round does nothing.  A sensor this app never turned on is
/// left alone when it is turned off: the reference only writes `off` while it owns the
/// sensor.
///
/// Two deliberate differences: a successful write is **not** retried (the reference
/// writes five more times, and every write makes the driver reconfigure the remote, which
/// costs the caller its HID registrations again), and every successful write reports
/// itself through `onStateWritten` so the caller can register its HID sources again.
public final class RemoteSensorKeepAwakeController {

    public typealias Writer = (Bool) -> IOReturn
    public typealias Scheduler = (Double, @escaping () -> Void) -> Void

    /// True while the sensor is on and the last write succeeded.
    public private(set) var isActive = false
    /// True while this app turned the sensor on.
    public private(set) var ownsSensor = false
    /// The result of the last write.
    public private(set) var lastResult = kIOReturnSuccess
    /// How many retries of the current round have been scheduled.
    public private(set) var scheduledRetries = 0
    /// The state the controller was last asked for.
    public private(set) var wanted = false

    /// Called after every successful write.
    ///
    /// Writing the property makes the driver reconfigure the remote, and HID
    /// registrations that already exist stop receiving reports without a removal
    /// callback - so the caller has to register its sources again.
    public var onStateWritten: ((Bool) -> Void)?

    private let writer: Writer
    private let scheduler: Scheduler
    private var generation = 0

    public init(writer: @escaping Writer = { RemoteSensorStateWriter.setSensorState($0) },
                scheduler: @escaping Scheduler = { delay, work in
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                }) {
        self.writer = writer
        self.scheduler = scheduler
    }

    /// Applies the wanted state and schedules the retries of the reference.
    public func apply(_ wanted: Bool) {
        generation += 1
        let round = generation
        self.wanted = wanted
        scheduledRetries = 0
        if wanted {
            write(on: true)
            // The reference retries five times whatever the result.  The first
            // write decides whether the retries start at all: a write that
            // succeeded already made the driver reconfigure the remote, and
            // every further write would break the caller's HID registrations
            // again, so only a failed write is followed by retries.  The
            // retries themselves do not look at their own result - the chain
            // runs all five delays whatever a retry returns, the way the
            // original did - so a retry that succeeded is still followed by
            // the next one.
            if lastResult != kIOReturnSuccess { schedule(attempt: 0, round: round) }
        } else if ownsSensor {
            write(on: false)
        } else {
            lastResult = kIOReturnSuccess
            isActive = false
        }
    }

    /// Drops the pending retries without writing.
    public func cancel() {
        generation += 1
        scheduledRetries = 0
    }

    private func write(on: Bool) {
        lastResult = writer(on)
        ownsSensor = on ? (lastResult == kIOReturnSuccess) : false
        isActive = on && lastResult == kIOReturnSuccess
        if lastResult == kIOReturnSuccess { onStateWritten?(on) }
    }

    private func schedule(attempt: Int, round: Int) {
        guard attempt < RemoteSensorKeepAwakePolicy.recoveryDelays.count else { return }
        scheduledRetries = attempt + 1
        scheduler(RemoteSensorKeepAwakePolicy.recoveryDelays[attempt]) { [weak self] in
            guard let self, self.generation == round, self.wanted else { return }
            self.write(on: true)
            self.schedule(attempt: attempt + 1, round: round)
        }
    }
}

/// Whether the remote's sensor is kept awake.
///
/// Off by default: a sensor that never sleeps costs remote battery.
public struct RemoteKeepAwakeSettings: Sendable, Equatable {

    public var isEnabled: Bool

    public init(isEnabled: Bool = false) {
        self.isEnabled = isEnabled
    }

    public static let defaults = RemoteKeepAwakeSettings()
}

/// Reads and writes the remote keep awake settings.
///
/// Stored on their own, not inside the pointer settings: those are part of the
/// exported configuration document.
public enum RemoteKeepAwakeSettingsStorage {

    public static let enabledKey = "mac-sir.power.remoteKeepAwake"

    public static func load(from defaults: UserDefaults = .standard) -> RemoteKeepAwakeSettings {
        RemoteKeepAwakeSettings(isEnabled: defaults.bool(forKey: enabledKey))
    }

    public static func save(_ settings: RemoteKeepAwakeSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.isEnabled, forKey: enabledKey)
    }
}

/// The remote keep awake settings as an observable object.
public final class RemoteKeepAwakeSettingsStore: ObservableObject {

    @Published public var settings: RemoteKeepAwakeSettings {
        didSet { RemoteKeepAwakeSettingsStorage.save(settings, to: defaults) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = RemoteKeepAwakeSettingsStorage.load(from: defaults)
    }
}
