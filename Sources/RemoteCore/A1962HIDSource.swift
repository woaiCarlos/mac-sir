import Foundation
import IOKit.hid

/// Reads button events from an Apple TV Siri Remote (A1962) over the system
/// HID stack.
///
/// Why usage mapping and not a bit mask: macOS exposes the remote as eight
/// separate HID services; the one carrying the buttons (PrimaryUsage 12/1)
/// declares every physical key as its own Input_Button element with a
/// distinct usage. Registering an IOHID value callback therefore yields
/// exactly which key was pressed - no decoding of the shared 0xFA bit mask is
/// required, and new firmware revisions keep working.
public final class A1962HIDSource {

    public static let appleVendorID = 76
    /// = first generation, = second generation.
    public static let supportedProductIDs: Set<Int> = [0x0266, 0x026D]

    public enum SourceError: Error, CustomStringConvertible {
        case managerCreationFailed
        case noDeviceFound

        public var description: String {
            switch self {
            case .managerCreationFailed: return "IOHIDManagerCreate failed"
            case .noDeviceFound: return "no A1962 remote found"
            }
        }
    }

    /// Result of one attempt to switch the remote's input stream on.
    public struct EnableAttempt: Sendable {
        public let usagePage: UInt32
        public let usage: UInt32
        public let reportID: UInt32
        public let result: IOReturn
        /// True when the write went to an Output element (report type 1)
        /// instead of a Feature element (report type 2).
        public let isOutput: Bool
        /// Length of the payload that was written.
        public let payloadLength: Int
    }

    private var manager: IOHIDManager?
    private var devices: [IOHIDDevice] = []
    private var pressedUsages: Set<HIDUsageKey> = []
    private let lock = NSLock()
    /// The queue the blocking device work runs on: opening a Bluetooth HID
    /// device and writing its enable reports take seconds, and the matching
    /// callback runs on the main run loop.
    private let workQueue = DispatchQueue(label: "local.mac-sir.hid-open")
    private let handler: (RemoteEvent) -> Void

    /// Whether the enable reports are written at all.
    ///
    /// Measured: the touch reports do not reach the HID stack on this machine
    /// with the writes on or off, so the writes are kept for the keep awake
    /// feature.
    public var autoEnable: Bool = true

    /// Holds the input-enable writes back while a voice session is streaming.
    ///
    /// The remote sends its audio over the same link the writes go out on, and
    /// a write in the middle of a session costs it a block of frames.  The
    /// caller sets this for the length of the session; the writes are not
    /// needed while audio is flowing anyway.
    public var suppressEnableWrites = false


    /// Reports every input-enable attempt, so callers can surface the result.
    public var onEnableAttempt: ((EnableAttempt) -> Void)?

    /// Called on an arbitrary queue when a device appears or disappears.
    public var onDeviceChange: ((Bool) -> Void)?

    /// Decides whether a device may be used; nil accepts every A1962.
    ///
    /// The filter runs before the device is opened, so a remote the user did
    /// not pick is never opened and never has its input stream switched on.
    public var deviceFilter: ((RemoteDeviceIdentity) -> Bool)?

    /// Called for every matched A1962, whether or not the filter accepts it.
    public var onDeviceSeen: ((RemoteDeviceIdentity) -> Void)?
    /// Called when a matched A1962 goes away.
    public var onDeviceGone: ((RemoteDeviceIdentity) -> Void)?

    /// Every A1962 the manager has seen, accepted or not.
    private var seen: [(device: IOHIDDevice, identity: RemoteDeviceIdentity)] = []

    /// The devices whose open is in flight on the work queue.
    ///
    /// An entry is removed by the attempt itself when it finishes, and by
    /// nothing else: a second open of the same device must not start while the
    /// first one is still waiting, and a device that came back while its open
    /// was in flight is picked up by that same attempt.
    private var opening: [IOHIDDevice] = []

    public init(handler: @escaping (RemoteEvent) -> Void) {
        self.handler = handler
    }

    // MARK: - Lifecycle

    public func start() throws {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager

        // Match every Apple HID device, then filter by Product ID ourselves so
        // both A1962 generations are handled by one manager.
        let match: [String: Any] = ["VendorID": Self.appleVendorID]
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, device in
            guard let ctx else { return }
            let source = Unmanaged<A1962HIDSource>.fromOpaque(ctx).takeUnretainedValue()
            source.handleDevice(device)
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, device in
            guard let ctx else { return }
            let source = Unmanaged<A1962HIDSource>.fromOpaque(ctx).takeUnretainedValue()
            source.handleRemoval(device)
        }, ctx)

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode!.rawValue)
        let rc = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard rc == kIOReturnSuccess else { throw SourceError.managerCreationFailed }
    }

    public func stop() {
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode!.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        manager = nil
        lock.lock()
        let open = devices
        devices.removeAll()
        seen.removeAll()
        lock.unlock()
        // The manager closes the devices it enumerated, but these were opened
        // by this client: the callbacks go first, then the open reference is
        // given back.  A restart (the device preference changed) must not
        // leave a callback behind that writes into a state that is gone.
        for device in open {
            IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
    }

    public var connectedDeviceCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return devices.count
    }

    /// Every A1962 that is currently visible, whether or not the filter
    /// accepts it - the settings need the whole list to offer a choice.
    public func availableDevices() -> [RemoteDeviceIdentity] {
        lock.lock()
        let identities = seen.map(\.identity)
        lock.unlock()
        // A remote exposes several HID collections and they share the serial
        // number; one remote must be one entry.  The identifier is what the
        // preference stores, so the entries are deduplicated by it - a
        // property that differs per collection must not split a remote into
        // several rows.
        var unique: [RemoteDeviceIdentity] = []
        var identifiers: Set<String> = []
        for identity in identities where identifiers.insert(identity.id).inserted {
            unique.append(identity)
        }
        return unique
    }

    /// The product ids of the devices that are open right now.
    ///
    /// The remote keep awake only applies to a remote this app has opened, the
    /// way the reference looks at its selected connected device.
    public func connectedProductIDs() -> [Int] {
        lock.lock()
        let open = devices
        let known = seen
        lock.unlock()
        return open.compactMap { device in
            known.first { CFEqual($0.device as CFTypeRef, device as CFTypeRef) }?.identity.productID
        }
    }

    /// Whether the filter accepts a device, by the identity cached for it.
    private func accepts(_ device: IOHIDDevice, filter: (RemoteDeviceIdentity) -> Bool) -> Bool {
        lock.lock()
        let identity = seen.first { CFEqual($0.device as CFTypeRef, device as CFTypeRef) }?.identity
        lock.unlock()
        // A device that was never seen is not one of ours; leave it alone.
        guard let identity else { return true }
        return filter(identity)
    }

    // MARK: - Input stream enable

    /// Switches the remote's input stream on.
    ///
    /// The remote expects a feature report of the form [reportID, 0xAF] on
    /// every Feature element of the device. The report ID is read from the
    /// HID descriptor rather than hard coded (A1962 reports 0xFF).
    /// Writes the enable report to every open device again, without blocking
    /// the caller.
    ///
    /// The writes take seconds on a Bluetooth remote and this is called from
    /// the main thread (after a restart, and when the Mac wakes up), so they
    /// run on the work queue.
    public func enableInputStreaming() {
        guard autoEnable, !suppressEnableWrites else { return }
        lock.lock()
        let snapshot = devices
        lock.unlock()
        guard !snapshot.isEmpty else { return }
        let padded = enablePayload == .paddedToFeatureSize
        let report = onEnableAttempt
        workQueue.async { [weak self] in
            for device in snapshot {
                guard let self, !self.suppressEnableWrites else { return }
                _ = A1962HIDSource.enableInputStream(on: device, padded: padded, report: report)
            }
        }
    }

    /// The payload length used for the enable write.
    ///
    /// The 2 byte form [reportID, 0xAF] is what the A1962 consumer feature
    /// element (report 0xFF) accepts. The vendor elements that carry the
    /// vendor touch reports (report IDs 1 and 2) reject it with
    /// kIOReturnBadArgument; they expect the full feature report size, i.e.
    /// [reportID, 0xAF] padded with zeroes to MaxFeatureReportSize.
    public enum EnablePayload {
        case short
        case paddedToFeatureSize
    }

    public var enablePayload: EnablePayload = .short

    /// Writes the input-enable report to a device.
    ///
    /// Shared with A1962InputReportSource: the vendor device has to be told
    /// to send its touch reports before they show up on the HID stack.
    public static func enableInputStream(on device: IOHIDDevice,
                                         padded: Bool = false,
                                         consumerOnly: Bool = false,
                                         report: ((EnableAttempt) -> Void)? = nil) -> [EnableAttempt] {
        var attempts: [EnableAttempt] = []
        let featureSize = max(maxFeatureReportSize(of: device), 2)

        // The reference writes to both element kinds:
        //   0x101 (Feature) -> feature report (type 2)
        //   0x81  (Output)  -> output report  (type 1)
        for (elementType, reportType) in [(0x101, kIOHIDReportTypeFeature), (0x81, kIOHIDReportTypeOutput)] {
            // The touch source writes the consumer feature element only: the
            // output elements and the elements that carry the touch reports
            // (report IDs 1 and 2) reject every payload on this remote, and
            // hammering them every few seconds is what kept the vendor stream
            // from delivering reports - a probe that writes nothing at all
            // receives them.
            if consumerOnly && elementType != 0x101 { continue }
            let elements = Self.matchingElements(in: device, elementType: elementType)
            for element in elements {
                let reportID = IOHIDElementGetReportID(element)
                if reportID == 0 {
                    // The reference writes the elements with report id 0 as
                    // well, and with a payload that is not [id, 0xAF]
                    //. This source
                    // used to skip them silently.  Which shape the remote
                    // accepts is tried here and logged.
                    var zeroPayloads: [[UInt8]] = [[0xAF], [0x00, 0xAF]]
                    var paddedZero = [UInt8(0xAF)]
                    while paddedZero.count < featureSize { paddedZero.append(0) }
                    zeroPayloads.append(paddedZero)
                    for var payload in zeroPayloads {
                        let length = CFIndex(payload.count)
                        let rc = payload.withUnsafeMutableBytes { raw in
                            IOHIDDeviceSetReport(device,
                                                 reportType,
                                                 CFIndex(reportID),
                                                 raw.baseAddress!.assumingMemoryBound(to: UInt8.self),
                                                 length)
                        }
                        let attempt = EnableAttempt(usagePage: IOHIDElementGetUsagePage(element),
                                                    usage: IOHIDElementGetUsage(element),
                                                    reportID: reportID,
                                                    result: rc,
                                                    isOutput: elementType == 0x81,
                                                    payloadLength: payload.count)
                        attempts.append(attempt)
                        report?(attempt)
                        if rc == kIOReturnSuccess { break }
                    }
                    continue
                }
                guard reportID <= 0xFF else { continue }
                if consumerOnly && (reportID == 1 || reportID == 2) { continue }
                // The 2 byte form [reportID, 0xAF] is the one the consumer
                // feature element accepts.  The vendor elements want the
                // full feature report size, so the padded form is tried as
                // well - whichever one the device accepts is used, and both
                // attempts are reported.
                let shortPayload: [UInt8] = [UInt8(reportID), 0xAF]
                var paddedPayload = shortPayload
                while paddedPayload.count < featureSize { paddedPayload.append(0) }
                let payloads = padded
                    ? [paddedPayload, shortPayload]
                    : [shortPayload, paddedPayload]

                for var payload in payloads {
                    let length = CFIndex(payload.count)
                    let rc = payload.withUnsafeMutableBytes { raw in
                        IOHIDDeviceSetReport(device,
                                             reportType,
                                             CFIndex(reportID),
                                             raw.baseAddress!.assumingMemoryBound(to: UInt8.self),
                                             length)
                    }
                    let attempt = EnableAttempt(usagePage: IOHIDElementGetUsagePage(element),
                                                 usage: IOHIDElementGetUsage(element),
                                                 reportID: reportID,
                                                 result: rc,
                                                 isOutput: elementType == 0x81,
                                                 payloadLength: payload.count)
                    attempts.append(attempt)
                    report?(attempt)
                    if rc == kIOReturnSuccess { break }
                }
            }
        }
        return attempts
    }

    // MARK: - Device handling

    private func handleDevice(_ device: IOHIDDevice) {
        guard let pid = Self.productID(of: device), Self.supportedProductIDs.contains(pid) else { return }
        // The vendor collections carry the touch reports and belong to
        // `A1962InputReportSource`.  Opening them here as well puts a second
        // handle on the same collection: every write then fails with
        // `kIOReturnExclusiveAccess` and the input report callback of the
        // vendor source never fires, so the whole touch surface falls back to
        // the packet capture.
        guard !Self.isVendorCollection(usagePage: Self.primaryUsagePage(of: device)) else { return }

        let identity = Self.identity(of: device)
        lock.lock()
        if !seen.contains(where: { CFEqual($0.device as CFTypeRef, device as CFTypeRef) }) {
            seen.append((device, identity))
        }
        // A device that is open already, or whose open is still waiting on the
        // work queue, must not be opened a second time.
        let busy = devices.contains { CFEqual($0 as CFTypeRef, device as CFTypeRef) }
            || opening.contains { CFEqual($0 as CFTypeRef, device as CFTypeRef) }
        lock.unlock()
        onDeviceSeen?(identity)

        // A remote the user did not pick is left alone: not opened, not
        // enabled, no callback registered.
        if let filter = deviceFilter, !filter(identity) { return }
        guard !busy else { return }

        // Opening a Bluetooth HID device and writing its enable reports block
        // for seconds, and this callback runs on the main run loop: both have
        // to happen somewhere else, or the whole app freezes while a remote
        // connects and the pointer and the keys only work seconds later.
        // This callback runs on the main thread only, so the check above and
        // the entry below cannot be interleaved by another match.
        lock.lock()
        opening.append(device)
        lock.unlock()
        workQueue.async { [weak self] in
            self?.openAndEnable(device)
        }
    }

    /// Opens a device and switches its input stream on.
    ///
    /// The open blocks for seconds on a Bluetooth remote, so it runs on the
    /// work queue.  Everything that touches the device list runs on the main
    /// thread, where the matching and the removal callbacks run: a device that
    /// went away while the open was waiting is closed again and never added
    /// back, and a connect can never be reported after the disconnect that
    /// followed it.
    private func openAndEnable(_ device: IOHIDDevice) {
        let rc = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }

            self.lock.lock()
            self.opening.removeAll { CFEqual($0 as CFTypeRef, device as CFTypeRef) }
            let entry = self.seen.first { CFEqual($0.device as CFTypeRef, device as CFTypeRef) }
            self.lock.unlock()

            // Nothing was registered yet, so a failed open leaves nothing behind.
            guard rc == kIOReturnSuccess else { return }
            // Removed, or the source was stopped, while the open was waiting.
            guard let entry else {
                let queue = self.workQueue
                queue.async { IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone)) }
                return
            }
            // The preference can change while the open is waiting.
            if let filter = self.deviceFilter, !filter(entry.identity) {
                let queue = self.workQueue
                queue.async { IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone)) }
                return
            }

            let ctx = Unmanaged.passUnretained(self).toOpaque()
            IOHIDDeviceRegisterInputValueCallback(device, { ctx, _, _, value in
                guard let ctx else { return }
                let source = Unmanaged<A1962HIDSource>.fromOpaque(ctx).takeUnretainedValue()
                source.handleValue(value)
            }, ctx)
            // The values have to arrive on the main run loop, which the work
            // queue does not have.
            IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode!.rawValue)

            self.lock.lock()
            let fresh = !self.devices.contains { CFEqual($0 as CFTypeRef, device as CFTypeRef) }
            if fresh { self.devices.append(device) }
            self.lock.unlock()
            guard fresh else { return }

            self.onDeviceChange?(true)

            // The remote needs its input stream switched on per device, as soon
            // as the device appears - the enable write is rejected (or ignored)
            // before the device is open.  It blocks as well, so it goes back to
            // the work queue; the callback is registered and the device is
            // scheduled by now, so no report can be lost.
            guard self.autoEnable, !self.suppressEnableWrites else { return }
            let padded = self.enablePayload == .paddedToFeatureSize
            let report = self.onEnableAttempt
            let queue = self.workQueue
            queue.async { [weak self] in
                guard let self, !self.suppressEnableWrites else { return }
                _ = A1962HIDSource.enableInputStream(on: device, padded: padded, report: report)
            }
        }
    }

    private func handleRemoval(_ device: IOHIDDevice) {
        lock.lock()
        // The manager matches every Apple HID device, so a Magic Keyboard or
        // Mouse going away arrives here too: only our own remotes may report a
        // change, or unplugging a keyboard would look like a lost remote.
        let known = seen.contains { CFEqual($0.device as CFTypeRef, device as CFTypeRef) }
            || devices.contains { CFEqual($0 as CFTypeRef, device as CFTypeRef) }
        let gone = seen.first { CFEqual($0.device as CFTypeRef, device as CFTypeRef) }?.identity
        seen.removeAll { CFEqual($0.device as CFTypeRef, device as CFTypeRef) }
        devices.removeAll { CFEqual($0 as CFTypeRef, device as CFTypeRef) }
        // Drop any button that was held when the device went away, otherwise a
        // stale "pressed" entry swallows the next press edge after reconnect.
        pressedUsages.removeAll()
        let stillConnected = !devices.isEmpty
        lock.unlock()
        guard known else { return }
        if let gone { onDeviceGone?(gone) }
        onDeviceChange?(stillConnected)
    }

    private func handleValue(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let type = IOHIDElementGetType(element)
        guard type == kIOHIDElementTypeInput_Button else { return }

        // The preference can change while a device stays connected, so the
        // filter is asked for every event and not only when the device
        // appeared.
        if let filter = deviceFilter, !accepts(IOHIDElementGetDevice(element), filter: filter) { return }

        let usage = HIDUsageKey(usagePage: IOHIDElementGetUsagePage(element),
                                usage: IOHIDElementGetUsage(element))
        let pressed = IOHIDValueGetIntegerValue(value) != 0

        lock.lock()
        let wasPressed = pressedUsages.contains(usage)
        if pressed {
            pressedUsages.insert(usage)
        } else {
            pressedUsages.remove(usage)
        }
        lock.unlock()

        // HID value callbacks repeat the current value; only act on edges.
        guard pressed != wasPressed else { return }

        if let button = A1962UsageMap.entry(for: usage) {
            handler(.button(button.button, pressed: pressed, usage: usage))
        } else {
            handler(.unrecognizedButton(usage: usage, pressed: pressed))
        }
    }

    // MARK: - Helpers

    /// The vendor usage page of the remote.
    ///
    /// Its two collections carry the touch reports; `A1962InputReportSource`
    /// owns them and this source must not open them.
    public static let vendorUsagePage: UInt32 = 0xFF00

    /// Usage page of the digitizer collection of the remote.  It belongs to
    /// the touch source as well, which attaches to a device whose primary
    /// usage page is 0x0D.
    public static let digitizerUsagePage: UInt32 = 0x0D

    /// Whether a collection with this primary usage page belongs to the touch
    /// source.
    public static func isVendorCollection(usagePage: UInt32?) -> Bool {
        usagePage == vendorUsagePage || usagePage == digitizerUsagePage
    }

    /// The primary usage page of a device, read from the HID stack.
    static func primaryUsagePage(of device: IOHIDDevice) -> UInt32? {
        guard let value = IOHIDDeviceGetProperty(device, "PrimaryUsagePage" as CFString) else { return nil }
        return (value as? NSNumber)?.uint32Value
    }

    private static func productID(of device: IOHIDDevice) -> Int? {
        guard let value = IOHIDDeviceGetProperty(device, "ProductID" as CFString) else { return nil }
        return (value as? NSNumber)?.intValue
    }

    /// The identity of a device, read from the properties of the HID stack.
    public static func identity(of device: IOHIDDevice) -> RemoteDeviceIdentity {
        RemoteDeviceIdentity(productID: productID(of: device) ?? 0,
                             productName: stringProperty("Product", of: device),
                             serialNumber: stringProperty("SerialNumber", of: device),
                             uniqueID: stringProperty("UniqueID", of: device),
                             physicalUniqueID: stringProperty("PhysicalDeviceUniqueID", of: device),
                             bluetoothAddress: stringProperty("DeviceAddress", of: device))
    }

    private static func stringProperty(_ name: String, of device: IOHIDDevice) -> String {
        guard let value = IOHIDDeviceGetProperty(device, name as CFString) else { return "" }
        return (value as? String) ?? ""
    }

    static func maxFeatureReportSize(of device: IOHIDDevice) -> Int {
        guard let value = IOHIDDeviceGetProperty(device, "MaxFeatureReportSize" as CFString),
              let number = value as? NSNumber else { return 2 }
        return number.intValue
    }

    static func matchingElements(in device: IOHIDDevice, elementType: Int) -> [IOHIDElement] {
        let match: [String: Any] = ["ElementType": elementType]
        guard let array = IOHIDDeviceCopyMatchingElements(device, match as CFDictionary, IOOptionBits(0)) else {
            return []
        }
        return (array as? [IOHIDElement]) ?? []
    }

    /// Diagnostic: every button element the device advertises.
    public func advertisedButtons() -> [(usage: HIDUsageKey, reportID: UInt32)] {
        lock.lock()
        let snapshot = devices
        lock.unlock()
        var result: [(HIDUsageKey, UInt32)] = []
        for device in snapshot {
            for element in Self.matchingElements(in: device, elementType: 0x002) {
                result.append((HIDUsageKey(usagePage: IOHIDElementGetUsagePage(element),
                                           usage: IOHIDElementGetUsage(element)),
                               IOHIDElementGetReportID(element)))
            }
        }
        return result
    }
}
