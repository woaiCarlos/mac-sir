import CoreBluetooth
import Foundation

/// Reads the battery of the remote over the BLE battery service (feature A9).
///
/// The HID instance of the A1962 carries neither a battery property nor a
/// battery element, so the reference implementation reads the battery over
/// CoreBluetooth: it looks for the battery service, reads the battery level
/// and a power state characteristic, and publishes both per device name.  This
/// probe does the same, with two differences that follow from what could be
/// recovered:
///
///   * the **UUID constants** of the reference could not be recovered, so the
/// standard battery service and battery level are used
///     and **every** characteristic of the service is read and logged.  The
///     first connection to a real remote therefore shows which characteristic
///     carries the power state, and the log line is the one of the reference
///     (`Battery power <name>=<state> (0xNN)` / `unknown=0xNN`),
///   * the reference keeps a table that maps peripheral identifiers to device
///     names; its rules were not recovered either, so the peripheral name is
///     used as it is.
///
/// The battery service is not unique to the remote - AirPods and the Magic
/// accessories expose it too - so only peripherals whose name looks like a
/// remote are adopted.  Everything else that is discovered is logged and
/// ignored.
///
/// The probe talks to CoreBluetooth on `queue` (the main queue by default)
/// and calls `onReading` / `onLog` there.
public final class BatteryProbe: NSObject {

    /// The standard BLE battery service.
    public static let batteryService = CBUUID(string: "180F")
    /// The standard BLE battery level characteristic.
    public static let batteryLevelCharacteristic = CBUUID(string: "2A19")
    /// How often a reading is refreshed while the probe runs.
    public static let defaultRefreshInterval: TimeInterval = 300
    /// How long to wait before a discovery that failed is tried again.
    public static let defaultRetryInterval: TimeInterval = 30
    /// How long a scan for the battery service runs when no connected
    /// peripheral offers it.
    public static let defaultScanDuration: TimeInterval = 6

    public typealias Scheduler = (TimeInterval, @escaping () -> Void) -> Void

    private let queue: DispatchQueue
    private let nameFilter: (String) -> Bool
    private let refreshInterval: TimeInterval
    private let retryInterval: TimeInterval
    private let scanDuration: TimeInterval
    private let schedule: Scheduler
    /// The chain that refreshes the battery again and again.
    private let refreshChain: BatteryRefreshChain

    private var central: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var characteristics: [UUID: [CBCharacteristic]] = [:]
    private var names: [UUID: String] = [:]
    private var levels: [UUID: Int] = [:]
    private var states: [UUID: RemoteBatteryChargingState] = [:]
    /// Bumped by every start and stop, so a refresh or a scan stop that was
    /// scheduled for an earlier run cannot fire into a later one.
    private var generation = 0
    private var running = false

    /// Called with every reading.
    public var onReading: ((RemoteBatteryReading) -> Void)?
    /// Called with everything worth knowing, in the order it happens.
    public var onLog: ((String) -> Void)?
    /// Called when the last peripheral the probe had adopted is gone.
    public var onForget: (() -> Void)?

    public init(queue: DispatchQueue = .main,
                nameFilter: @escaping (String) -> Bool = BatteryProbe.looksLikeRemote,
                refreshInterval: TimeInterval = BatteryProbe.defaultRefreshInterval,
                retryInterval: TimeInterval = BatteryProbe.defaultRetryInterval,
                scanDuration: TimeInterval = BatteryProbe.defaultScanDuration,
                schedule: @escaping Scheduler = { delay, work in
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                }) {
        self.queue = queue
        self.nameFilter = nameFilter
        self.refreshInterval = refreshInterval
        self.retryInterval = retryInterval
        self.scanDuration = scanDuration
        self.schedule = schedule
        self.refreshChain = BatteryRefreshChain(interval: refreshInterval, schedule: schedule)
    }

    /// Whether a peripheral name can be the remote.
    public static func looksLikeRemote(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered.contains("remote") || lowered.contains("siri")
    }

    /// Whether a peripheral name belongs to one of the remotes the HID stack
    /// knows.
    ///
    /// An A1962 answers to its product name or its serial number over
    /// Bluetooth - "C08X41ACJ90P", not a name that contains "remote" or
    /// "siri" - so `looksLikeRemote` alone rejects the very remote the app
    /// is driving.  The HID stack already told the app which devices are
    /// remotes, and this compares the peripheral name with those identities.
    public static func matchesKnownRemote(_ name: String, devices: [RemoteDeviceIdentity]) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return devices.contains { device in
            let forms = [device.productName,
                         device.serialNumber,
                         device.uniqueID,
                         device.physicalUniqueID,
                         device.bluetoothAddress]
            return forms.contains { form in
                !form.isEmpty && form.compare(trimmed, options: .caseInsensitive) == .orderedSame
            }
        }
    }

    /// Whether the probe is running.
    public var isProbing: Bool { running }

    /// Starts looking for the battery service.
    ///
    /// Creating the central manager is what makes the system ask for the
    /// Bluetooth permission, so it only happens here - never on a launch that
    /// did not ask for the battery.
    public func start() {
        guard !running else { return }
        running = true
        generation += 1
        if central == nil {
            log("starting")
            central = CBCentralManager(delegate: self, queue: queue)
        } else {
            beginDiscovery()
        }
    }

    /// Stops the probe and forgets what it read.
    public func stop() {
        guard running else { return }
        running = false
        generation += 1
        central?.stopScan()
        for peripheral in peripherals.values where peripheral.state == .connected || peripheral.state == .connecting {
            central?.cancelPeripheralConnection(peripheral)
        }
        peripherals.removeAll()
        characteristics.removeAll()
        names.removeAll()
        levels.removeAll()
        states.removeAll()
        log("stopped")
    }

    /// Reads every known characteristic again.
    public func refresh() {
        guard running else { return }
        for (identifier, peripheral) in peripherals where peripheral.state == .connected {
            for characteristic in characteristics[identifier] ?? [] where characteristic.properties.contains(.read) {
                peripheral.readValue(for: characteristic)
            }
        }
        scheduleRefresh()
    }

    // MARK: - Discovery

    /// Looks for the battery service.
    ///
    /// `scan` is false for the retries: a remote that connects later is
    /// already in `retrieveConnectedPeripherals`, and a retry must not keep
    /// the radio scanning for the rest of the app's life.
    private func beginDiscovery(scan: Bool = true) {
        guard running, let central, central.state == .poweredOn else { return }
        let connected = central.retrieveConnectedPeripherals(withServices: [Self.batteryService])
        log("connected peripherals offering the battery service: \(connected.count)")
        var adopted = 0
        for peripheral in connected where adopt(peripheral) { adopted += 1 }
        guard adopted == 0 else { return }
        guard scan else {
            scheduleDiscoveryRetry()
            return
        }

        log("scanning for \(scanDuration) s")
        central.scanForPeripherals(withServices: [Self.batteryService], options: nil)
        let run = generation
        schedule(scanDuration) { [weak self] in
            guard let self, self.running, self.generation == run else { return }
            self.central?.stopScan()
            self.log("scan finished, \(self.peripherals.count) remote(s) adopted")
            if self.peripherals.isEmpty {
                self.scheduleDiscoveryRetry()
            }
        }
    }

    /// Looks again when nothing was adopted.
    ///
    /// A remote that connects after the last discovery has to be picked up,
    /// or the panel would show no battery for the rest of the app's life.
    /// The retry only asks for the peripherals that are already connected:
    /// scanning would keep the radio busy for nothing.
    private func scheduleDiscoveryRetry() {
        let run = generation
        schedule(retryInterval) { [weak self] in
            guard let self, self.running, self.generation == run else { return }
            guard self.peripherals.isEmpty else { return }
            self.log("nothing adopted, looking again")
            self.beginDiscovery(scan: false)
        }
    }

    /// Takes a peripheral into the probe.  Returns whether it was adopted.
    @discardableResult
    private func adopt(_ peripheral: CBPeripheral) -> Bool {
        let name = peripheral.name ?? ""
        guard nameFilter(name) else {
            log("ignoring \(name.isEmpty ? "an unnamed peripheral" : name): not a remote")
            return false
        }
        let identifier = peripheral.identifier
        guard peripherals[identifier] == nil else { return true }
        peripherals[identifier] = peripheral
        names[identifier] = name.isEmpty ? "Siri Remote" : name
        peripheral.delegate = self
        log("adopted \(names[identifier] ?? "Siri Remote")")
        if peripheral.state == .connected {
            peripheral.discoverServices([Self.batteryService])
        } else {
            central?.connect(peripheral, options: nil)
        }
        return true
    }

    /// Schedules the next refresh of the battery.
    ///
    /// A refresh schedules the next one and a remote that reconnects
    /// schedules a refresh as well, so the chain has to know that a block is
    /// already waiting: without that guard every reconnect would add a chain
    /// of its own and the battery would be read many times more often than
    /// the interval asks for.  Exposed so the chain can be checked without a
    /// remote.
    public func scheduleRefresh() {
        let run = generation
        refreshChain.schedule(generation: run) { [weak self] in
            guard let self, self.running, self.generation == run else { return }
            self.refresh()
        }
    }

    /// Tries the discovery of a peripheral again.
    ///
    /// A discovery that failed must not leave the probe reading once and then
    /// staying silent: the panel would show an old reading forever.
    private func scheduleRetry(for peripheral: CBPeripheral) {
        let run = generation
        schedule(retryInterval) { [weak self] in
            guard let self, self.running, self.generation == run else { return }
            guard peripheral.state == .connected else { return }
            self.log("retrying \(peripheral.name ?? "the remote")")
            peripheral.discoverServices([Self.batteryService])
        }
    }

    private func publish(_ identifier: UUID) {
        let reading = RemoteBatteryReading(deviceName: names[identifier] ?? "Siri Remote",
                                           level: levels[identifier],
                                           charging: states[identifier] ?? RemoteBatteryChargingState(rawValue: 3),
                                           updatedAt: Date().timeIntervalSince1970)
        onReading?(reading)
    }

    private func log(_ message: String) {
        onLog?(message)
    }
}

// MARK: - CBCentralManagerDelegate

extension BatteryProbe: CBCentralManagerDelegate {

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            log("bluetooth is on")
            beginDiscovery()
        case .poweredOff:
            log("bluetooth is off")
        case .unauthorized:
            log("bluetooth access is not granted")
        case .unsupported:
            log("bluetooth is not supported on this Mac")
        case .resetting:
            log("bluetooth is resetting")
        case .unknown:
            log("bluetooth state is unknown")
        @unknown default:
            log("bluetooth state \(central.state.rawValue)")
        }
    }

    public func centralManager(_ central: CBCentralManager,
                               didDiscover peripheral: CBPeripheral,
                               advertisementData: [String: Any],
                               rssi RSSI: NSNumber) {
        adopt(peripheral)
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        log("connected to \(peripheral.name ?? "an unnamed peripheral")")
        peripheral.discoverServices([Self.batteryService])
    }

    public func centralManager(_ central: CBCentralManager,
                               didFailToConnect peripheral: CBPeripheral,
                               error: Error?) {
        log("could not connect to \(peripheral.name ?? "an unnamed peripheral"): \(error?.localizedDescription ?? "no reason")")
        forget(peripheral)
    }

    public func centralManager(_ central: CBCentralManager,
                               didDisconnectPeripheral peripheral: CBPeripheral,
                               error: Error?) {
        log("disconnected from \(peripheral.name ?? "an unnamed peripheral")")
        forget(peripheral)
    }

    private func forget(_ peripheral: CBPeripheral) {
        let identifier = peripheral.identifier
        peripherals.removeValue(forKey: identifier)
        characteristics.removeValue(forKey: identifier)
        names.removeValue(forKey: identifier)
        levels.removeValue(forKey: identifier)
        states.removeValue(forKey: identifier)
        // The retry chain stops as soon as something was adopted, so a remote
        // that drops and comes back would never be read again; and the
        // reading of a remote that is gone must not stay on screen.
        if peripherals.isEmpty {
            onForget?()
            scheduleDiscoveryRetry()
        }
    }
}

// MARK: - CBPeripheralDelegate

extension BatteryProbe: CBPeripheralDelegate {

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = peripheral.services else {
            log("no services: \(error?.localizedDescription ?? "no reason")")
            scheduleRetry(for: peripheral)
            return
        }
        var found = false
        for service in services {
            log("service \(service.uuid.uuidString)")
            if service.uuid == Self.batteryService {
                found = true
                // Every characteristic is discovered, not only the ones this
                // build knows: the power state characteristic of the remote
                // has to show up in the log.
                peripheral.discoverCharacteristics(nil, for: service)
            }
        }
        if !found {
            log("the battery service is missing")
            scheduleRetry(for: peripheral)
        }
    }

    public func peripheral(_ peripheral: CBPeripheral,
                           didDiscoverCharacteristicsFor service: CBService,
                           error: Error?) {
        guard let found = service.characteristics else {
            log("no characteristics: \(error?.localizedDescription ?? "no reason")")
            scheduleRetry(for: peripheral)
            return
        }
        let identifier = peripheral.identifier
        characteristics[identifier] = found
        for characteristic in found {
            log("characteristic \(characteristic.uuid.uuidString) properties=\(Self.describe(characteristic.properties))")
        }
        for characteristic in found where characteristic.properties.contains(.read) {
            peripheral.readValue(for: characteristic)
        }
        scheduleRefresh()
    }

    public func peripheral(_ peripheral: CBPeripheral,
                           didUpdateValueFor characteristic: CBCharacteristic,
                           error: Error?) {
        guard error == nil, let data = characteristic.value else {
            log("could not read \(characteristic.uuid.uuidString): \(error?.localizedDescription ?? "no reason")")
            return
        }
        let identifier = peripheral.identifier
        let value = [UInt8](data)
        let name = names[identifier] ?? "Siri Remote"

        if characteristic.uuid == Self.batteryLevelCharacteristic {
            if let level = RemoteBatteryParser.level(from: value) {
                levels[identifier] = level
                log("Battery level \(name)=\(level)")
            } else {
                log("Battery level \(name) refused: \(value.map { String(format: "0x%02X", $0) }.joined(separator: " "))")
            }
        } else {
            // Only a single byte can be the power state; anything else is a
            // characteristic this build does not understand.
            guard value.count == 1 else {
                log("characteristic \(characteristic.uuid.uuidString) carries \(value.count) bytes; not a power state")
                return
            }
            let state = RemoteBatteryParser.chargingState(from: value)
            // Several characteristics are read and only one of them is the
            // power state: a known value must not be overwritten by an
            // unknown one.
            if state.isKnown || states[identifier]?.isKnown != true {
                states[identifier] = state
            }
            log("Battery power \(name)=\(state.logLine)")
        }
        publish(identifier)
    }

    static func describe(_ properties: CBCharacteristicProperties) -> String {
        var parts: [String] = []
        if properties.contains(.read) { parts.append("read") }
        if properties.contains(.write) { parts.append("write") }
        if properties.contains(.notify) { parts.append("notify") }
        if properties.contains(.indicate) { parts.append("indicate") }
        return parts.isEmpty ? "none" : parts.joined(separator: "+")
    }
}

// MARK: - The refresh chain

/// Keeps the refresh chain of the battery probe from doubling itself.
///
/// Every refresh schedules the next one, and a remote that reconnects
/// schedules a refresh as well.  Without a guard every reconnect would add a
/// chain of its own: the battery would be read many times more often than
/// the interval asks for, and the radio traffic of the app would grow with
/// every reconnect.
///
/// The waiting block belongs to the generation it was scheduled in: a block
/// of an earlier generation must neither keep the chain of the current
/// generation from being scheduled nor cancel it when it comes due.
public final class BatteryRefreshChain {

    /// Hands a block to the run loop after a delay.
    public typealias Scheduler = (TimeInterval, @escaping () -> Void) -> Void

    private let interval: TimeInterval
    private let scheduler: Scheduler
    /// Guards `pending`.  A probe may be built on any queue while the
    /// scheduler hands its blocks to another one, so the two sides of the
    /// chain must not touch the waiting generation at the same time.
    private let lock = NSLock()
    /// The generation whose block is waiting, if any.
    private var pending: Int?

    /// - Parameters:
    ///   - interval: how long a refresh waits before it comes due.
    ///   - schedule: hands the waiting block to the run loop.
    public init(interval: TimeInterval, schedule: @escaping Scheduler) {
        self.interval = interval
        self.scheduler = schedule
    }

    /// The generation whose block is waiting, if any.
    public var pendingGeneration: Int? {
        lock.lock()
        defer { lock.unlock() }
        return pending
    }

    /// Schedules the next refresh of `generation`.
    ///
    /// Nothing happens when a block of the same generation is already
    /// waiting.  `action` runs when the block comes due - but not when a
    /// newer generation has taken the place of the block in the meantime.
    public func schedule(generation: Int, action: @escaping () -> Void) {
        lock.lock()
        guard pending != generation else {
            lock.unlock()
            return
        }
        pending = generation
        lock.unlock()
        scheduler(interval) { [weak self] in
            guard let self else { return }
            // A block that a newer generation has replaced belongs to a run
            // that is over: it must not clear the waiting block of the
            // current generation.
            self.lock.lock()
            guard self.pending == generation else {
                self.lock.unlock()
                return
            }
            self.pending = nil
            self.lock.unlock()
            // The action runs without the lock: it schedules the next
            // refresh of the chain itself.
            action()
        }
    }
}
