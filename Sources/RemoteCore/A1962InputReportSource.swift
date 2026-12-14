import Foundation
import IOKit.hid

/// Reads the A1962 vendor input reports from the macOS HID stack.
///
/// The callback is registered **per device**
/// (`IOHIDDeviceRegisterInputReportCallback`) and not on the manager - and
/// the device level API needs a
/// preallocated report buffer.  With the manager level registration the
/// vendor reports of a Bluetooth remote never arrive.
///
/// The vendor device of the remote declares
/// two input reports: report 1 carries one contact, report 2 carries two.
/// A1962ReportDecoder turns them into touch events.
public final class A1962InputReportSource {

    /// Apple vendor id.
    public static let vendorID: Int = 76
    /// Usage page of the vendor collection of the remote.
    public static let vendorUsagePage: UInt32 = 0xFF00
    /// Usage of the vendor collection that carries the touch reports.
    public static let vendorUsage: UInt32 = 0x10
    /// Usage page of the digitizer collection.
    ///
    /// Match a device whose PrimaryUsagePage is 0x0D with PrimaryUsage 0x10,
    /// and skip every other instance of the remote.  This source used to match
    /// only the vendor collection, and no touch report ever arrived.
    public static let digitizerUsagePage: UInt32 = 0x0D

    /// Whether the reference attaches to a device with this usage.
    public static func attaches(usagePage: Int, usage: Int) -> Bool {
        if usagePage == Int(digitizerUsagePage) { return true }
        return usagePage == Int(vendorUsagePage) && usage == Int(vendorUsage)
    }

    public enum SourceError: Error, CustomStringConvertible {
        case managerCreationFailed

        public var description: String {
            switch self {
            case .managerCreationFailed: return "IOHIDManagerCreate failed"
            }
        }
    }

    /// One report exactly as it arrived from the HID stack.
    public struct RawReport {
        /// The report id the HID stack reported.
        public let reportID: UInt32
        /// The report type (input / output / feature).
        public let type: UInt32
        /// The report bytes.  Depending on the device the report id is
        /// either part of them or not - the decoder accepts both forms.
        public let bytes: [UInt8]

        public var hex: String {
            bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
        }
    }

    public var onEvent: ((RemoteEvent) -> Void)?
    /// Every report the vendor device sends, decoded or not.
    public var onRawReport: ((RawReport) -> Void)?
    public var onDeviceChange: ((Bool) -> Void)?
    public var onLog: ((String) -> Void)?

    /// Writes the input-enable report to the device as soon as it appears.
    public var autoEnable: Bool = true

    /// Holds the input-enable writes back while a voice session is streaming.
    ///
    /// The remote sends its audio over the same link the writes go out on, and
    /// a write in the middle of a session costs it a block of frames.  The
    /// caller sets this for the length of the session; the writes are not
    /// needed while audio is flowing anyway.
    public var suppressEnableWrites = false


    /// Decides whether a device may be used; nil accepts every vendor device.
    ///
    /// The touch surface of a remote the user did not pick must not move the
    /// pointer, so the same filter the button source uses runs here - for every
    /// report, because the preference can change while a device stays
    /// connected.
    public var deviceFilter: ((RemoteDeviceIdentity) -> Bool)?

    /// The identity of every device that was attached, so a report can be
    /// attributed without reading the HID properties again.
    private var identities: [(device: IOHIDDevice, identity: RemoteDeviceIdentity)] = []

    private var manager: IOHIDManager?
    private var devices: [IOHIDDevice] = []
    private let lock = NSLock()
    /// The queue the blocking device work runs on: writing the enable reports
    /// takes seconds on a Bluetooth remote, and the matching callback runs on
    /// the main run loop.  The open of a device is not one of them - it runs
    /// synchronously, on the thread of the matching callback.
    private let workQueue = DispatchQueue(label: "local.mac-sir.vendor-open")

    /// The preallocated report buffer of one device.
    ///
    /// The device level callback writes into a buffer that this client owns,
    /// so it has to stay alive as long as the callback is registered. Every
    /// device gets its own buffer - the remote exposes several vendor
    /// instances, and freeing one buffer would pull the ground from under
    /// the callback of another device.
    private struct DeviceBuffer {
        let device: IOHIDDevice
        let pointer: UnsafeMutablePointer<UInt8>
        let length: CFIndex
    }

    private var buffers: [DeviceBuffer] = []

    /// The devices whose open is in flight on the work queue.
    ///
    /// An entry is removed by the attempt itself when it finishes, and by
    /// nothing else: a second open of the same device must not start while the
    /// first one is still waiting, and a device that came back while its open
    /// was in flight is picked up by that same attempt.
    private var opening: [IOHIDDevice] = []
    /// The devices that were opened with seize, so they are closed the same
    /// way: a plain close does not give a seized collection back.
    private var seized: [IOHIDDevice] = []

    public init() {}

    // MARK: - Lifecycle

    public func start() throws {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager

        // Every Apple vendor device is matched and filtered in handleDevice,
        // the way the button source does it: a matching dictionary that
        // carried two usage pages matched nothing at all.
        let match: [String: Any] = ["VendorID": Self.vendorID]
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)

        let ctx = Unmanaged.passUnretained(self).toOpaque()

        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, device in
            guard let ctx else { return }
            let source = Unmanaged<A1962InputReportSource>.fromOpaque(ctx).takeUnretainedValue()
            source.handleDevice(device)
        }, ctx)

        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, device in
            guard let ctx else { return }
            let source = Unmanaged<A1962InputReportSource>.fromOpaque(ctx).takeUnretainedValue()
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
        identities.removeAll()
        lock.unlock()
        // The report callbacks write into the buffers that are freed below, so
        // they have to go first: a restart (the device preference changed)
        // must not leave a callback behind that writes into freed memory.
        for device in open { unregister(device) }
        releaseAllBuffers()
        // A restart has to be able to open the collections again, so they are
        // closed here - with the options they were opened with.
        lock.lock()
        let seizedNow = seized
        seized.removeAll()
        lock.unlock()
        let queue = workQueue
        queue.async {
            for device in open {
                let options = seizedNow.contains { CFEqual($0 as CFTypeRef, device as CFTypeRef) }
                    ? IOOptionBits(kIOHIDOptionsTypeSeizeDevice)
                    : IOOptionBits(kIOHIDOptionsTypeNone)
                IOHIDDeviceClose(device, options)
            }
        }
    }

    public var connectedDeviceCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return devices.count
    }

    /// Writes the input-enable report to every attached device again, for
    /// example after the Mac woke from sleep: the report is otherwise only
    /// written when a device attaches.
    public func enableInputStreaming() {
        // Nothing is written while the writes are switched off: a probe that
        // writes nothing at all receives the touch reports, and writing the
        // enable and unlock reports every few seconds is what kept this
        // source from receiving any.
        guard autoEnable, !suppressEnableWrites else { return }
        lock.lock()
        let snapshot = devices
        lock.unlock()
        guard !snapshot.isEmpty else { return }
        let log = onLog
        workQueue.async { [weak self] in
            for device in snapshot {
                // Asked again here, at the moment of the write: this block was
                // queued when the call was made, and a voice session that
                // started in between must not have the writes land in the
                // middle of its audio.
                guard let self, !self.suppressEnableWrites else {
                    log?("enable report held back, a voice session is streaming")
                    return
                }
                let attempts = A1962HIDSource.enableInputStream(on: device, consumerOnly: true)
                for attempt in attempts {
                    log?("enable report=0x\(String(format: "%02X", attempt.reportID)) len=\(attempt.payloadLength) result=0x\(String(format: "%X", attempt.result))")
                }
                Self.writeUnlockReport(device, log: log)
            }
        }
    }

    /// Writes feature report 0xF0 with the single byte 0xAF.
    ///
    /// The remote stays silent until it receives it, and it has to be written
    /// again on every connect.  Measured on an A1962 by open-appleremote
    /// (https://github.com/a-funk/open-appleremote, docs/PROTOCOL.md).  The
    /// report this app wrote until now was 0xFF with two bytes: the remote
    /// answers that with success, but it does not stream for it.
    private static func writeUnlockReport(_ device: IOHIDDevice, log: ((String) -> Void)?) {
        var payload: [UInt8] = [0xAF]
        let result = payload.withUnsafeBufferPointer { buffer -> IOReturn in
            guard let base = buffer.baseAddress else { return kIOReturnBadArgument }
            return IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, CFIndex(0xF0),
                                        base, CFIndex(buffer.count))
        }
        log?("unlock report=0xF0 len=1 result=0x\(String(format: "%X", result))")
    }

    // MARK: - Device handling

    private func handleDevice(_ device: IOHIDDevice) {
        let usagePage = (IOHIDDeviceGetProperty(device, "PrimaryUsagePage" as CFString) as? NSNumber)?.intValue ?? -1
        let usage = (IOHIDDeviceGetProperty(device, "PrimaryUsage" as CFString) as? NSNumber)?.intValue ?? -1
        let productID = (IOHIDDeviceGetProperty(device, "ProductID" as CFString) as? NSNumber)?.intValue ?? 0
        guard A1962HIDSource.supportedProductIDs.contains(productID) else {
            onLog?("vendor device ignored: product 0x\(String(format: "%04X", productID))")
            return
        }
        guard Self.attaches(usagePage: usagePage, usage: usage) else {
            onLog?("vendor device ignored: usage page 0x\(String(format: "%04X", max(usagePage, 0))) usage 0x\(String(format: "%04X", max(usage, 0)))")
            return
        }
        onLog?("vendor device product 0x\(String(format: "%04X", productID)) usage page 0x\(String(format: "%04X", max(usagePage, 0))) usage 0x\(String(format: "%04X", max(usage, 0)))")

        lock.lock()
        if !identities.contains(where: { CFEqual($0.device as CFTypeRef, device as CFTypeRef) }) {
            identities.append((device, A1962HIDSource.identity(of: device)))
        }
        // A device that is open already, or whose open is still waiting on the
        // work queue, must not be opened a second time.
        let busy = devices.contains { CFEqual($0 as CFTypeRef, device as CFTypeRef) }
            || opening.contains { CFEqual($0 as CFTypeRef, device as CFTypeRef) }
        lock.unlock()
        guard !busy else { return }

        if let filter = deviceFilter, !accepts(device, filter: filter) {
            onLog?("vendor device ignored: another remote is preferred")
            return
        }

        // Opening a Bluetooth HID device blocks for seconds and this callback
        // runs on the run loop that was current when start() was called - the
        // main run loop in the app and in the command line probe: the enable
        // write has to happen somewhere else, or the whole app freezes while a
        // remote connects and the pointer and the keys only work seconds
        // later.  The open itself stays on this thread on purpose - the probe
        // that receives the reports of this remote opens the device there as
        // well.
        // The report callback and its buffer are set up once the open came
        // back, on the thread of the matching callback: a device that went
        // away while the open was waiting must not keep a callback that
        // writes into a buffer nobody frees.  The manager delivers its
        // matching and its removal callback on the one run loop it was
        // scheduled on, so the check above and the entry below cannot be
        // interleaved by another match.
        lock.lock()
        opening.append(device)
        lock.unlock()
        // Open, register and schedule on the thread the matching callback runs
        // on.  The probe that receives the reports of this remote does all
        // three on the one run loop it runs, and this source used to open on
        // a queue without a run loop and register later on the main thread.
        openAndEnable(device)
    }

    /// Opens a device and switches its input stream on.
    ///
    /// The open blocks for seconds on a Bluetooth remote and it runs
    /// synchronously, on the thread of the matching callback - it is not put
    /// on the work queue, which carries the enable writes and the closing of
    /// a device that went away.  Everything that touches the device list, the
    /// report callback and its buffer runs on the main thread, where the
    /// matching and the removal callbacks run: a device that went away while
    /// the open was waiting is closed again and never added back, and a
    /// connect can never be reported after the disconnect that followed it.
    private func openAndEnable(_ device: IOHIDDevice) {
        // A plain open, the way the probe that receives frames does it.
        //
        // Seizing the collection was tried in 0.77.3 and stops the remote from
        // streaming its touch reports altogether: the packet capture then sees
        // packets but no report at all, so it is not used.
        let openOptions = IOOptionBits(kIOHIDOptionsTypeNone)
        let rc = IOHIDDeviceOpen(device, openOptions)

        do {
            self.lock.lock()
            self.opening.removeAll { CFEqual($0 as CFTypeRef, device as CFTypeRef) }
            let tracked = self.identities.contains { CFEqual($0.device as CFTypeRef, device as CFTypeRef) }
            self.lock.unlock()

            // Nothing was registered yet, so a failed open leaves nothing behind.
            guard rc == kIOReturnSuccess else { return }
            // Removed, or the source was stopped, while the open was waiting.
            guard tracked else {
                let queue = self.workQueue
                queue.async { IOHIDDeviceClose(device, openOptions) }
                return
            }
            // The preference can change while the open is waiting.
            if let filter = self.deviceFilter, !self.accepts(device, filter: filter) {
                let queue = self.workQueue
                queue.async { IOHIDDeviceClose(device, openOptions) }
                return
            }

            // A device that is open already must not be opened a second time.
            // The report buffer of the second attempt would be allocated,
            // registered and put into the list of the buffers, and it would
            // stay there until the source is stopped - the buffer of a device
            // is freed once, when the device goes away.  The check runs
            // before the buffer is allocated, so a duplicate open leaves
            // nothing behind.  A device that is new is opened in the same
            // order as before.
            self.lock.lock()
            let fresh = !self.devices.contains { CFEqual($0 as CFTypeRef, device as CFTypeRef) }
            self.lock.unlock()
            guard fresh else { return }

            // The device level callback writes into a buffer that this client
            // owns, so it has to be as large as the biggest input report.
            let size = max(A1962InputReportSource.maxInputReportSize(of: device), 1)
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
            buffer.initialize(repeating: 0, count: size)
            let ctx = Unmanaged.passUnretained(self).toOpaque()
            IOHIDDeviceRegisterInputReportCallback(device,
                                                    buffer,
                                                    CFIndex(size),
                                                    self.reportCallback,
                                                    ctx)
            // The value callback is registered on the same device next to
            // the report callback, so the touch data may also arrive as
            // element values and not as reports.  The first twenty values and
            // then every two hundredth are written to the log.
            IOHIDDeviceRegisterInputValueCallback(device, self.valueCallback, ctx)

            self.lock.lock()
            self.buffers.append(DeviceBuffer(device: device, pointer: buffer, length: CFIndex(size)))
            self.devices.append(device)
            self.lock.unlock()

            // The reports have to arrive on the main run loop, which the work
            // queue does not have.
            IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode!.rawValue)

            let isSeized = openOptions == IOOptionBits(kIOHIDOptionsTypeSeizeDevice)
            self.lock.lock()
            if isSeized, !self.seized.contains(where: { CFEqual($0 as CFTypeRef, device as CFTypeRef) }) {
                self.seized.append(device)
            }
            self.lock.unlock()
            self.onDeviceChange?(true)
            self.onLog?("vendor device attached (seized=\(isSeized))")

            // The remote only sends the touch reports once its input stream has
            // been switched on.  That write blocks as well, so it goes back to
            // the work queue; the callback is registered and the device is
            // scheduled by now, so no report can be lost.
            guard self.autoEnable, !self.suppressEnableWrites else { return }
            let log = self.onLog
            let queue = self.workQueue
            queue.async { [weak self] in
                guard let self, !self.suppressEnableWrites else {
                    log?("enable report held back, a voice session is streaming")
                    return
                }
                // Every writable element of the device is written: the
                // feature elements (type 2) and the output elements (type 1),
                // every report id up to 0xFF, and the result is discarded.
                // This source used to write the consumer feature element only
                // and skip the report ids 1 and 2 that carry the touch
                // reports.
                let attempts = A1962HIDSource.enableInputStream(on: device,
                                                                padded: true,
                                                                consumerOnly: false)
                for attempt in attempts {
                    log?("enable report id=\(attempt.reportID) len=\(attempt.payloadLength) result=\(attempt.result)")
                }
                Self.writeUnlockReport(device, log: log)
            }
        }
    }

    private func handleRemoval(_ device: IOHIDDevice) {
        // The callback is unregistered again when the device goes away.
        unregister(device)
        releaseBuffer(of: device)
        lock.lock()
        let known = devices.contains { CFEqual($0 as CFTypeRef, device as CFTypeRef) }
            || identities.contains { CFEqual($0.device as CFTypeRef, device as CFTypeRef) }
        identities.removeAll { CFEqual($0.device as CFTypeRef, device as CFTypeRef) }
        devices.removeAll { CFEqual($0 as CFTypeRef, device as CFTypeRef) }
        seized.removeAll { CFEqual($0 as CFTypeRef, device as CFTypeRef) }
        lock.unlock()
        // Only our own devices may report a change: the manager also matches
        // the vendor collections of other Apple devices.
        guard known else { return }
        onDeviceChange?(false)
        onLog?("vendor device detached")
    }

    /// Whether the filter accepts a device, by the identity cached for it.
    private func accepts(_ device: IOHIDDevice, filter: (RemoteDeviceIdentity) -> Bool) -> Bool {
        lock.lock()
        let identity = identities.first { CFEqual($0.device as CFTypeRef, device as CFTypeRef) }?.identity
        lock.unlock()
        guard let identity else { return true }
        return filter(identity)
    }

    /// Removes the report callback of a device.
    ///
    /// A NULL callback unregisters it; the buffer argument is ignored in
    /// that case, but the Swift binding wants a valid pointer.
    private func unregister(_ device: IOHIDDevice) {
        let dummy = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        dummy.initialize(repeating: 0, count: 1)
        IOHIDDeviceRegisterInputReportCallback(device, dummy, 0, nil, nil)
        IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
        dummy.deinitialize(count: 1)
        dummy.deallocate()
    }

    /// Frees the report buffer of one device.
    private func releaseBuffer(of device: IOHIDDevice) {
        lock.lock()
        guard let index = buffers.firstIndex(where: { CFEqual($0.device as CFTypeRef, device as CFTypeRef) }) else {
            lock.unlock()
            return
        }
        let entry = buffers.remove(at: index)
        lock.unlock()
        entry.pointer.deinitialize(count: Int(entry.length))
        entry.pointer.deallocate()
    }

    /// Frees every report buffer.
    private func releaseAllBuffers() {
        lock.lock()
        let entries = buffers
        buffers.removeAll()
        lock.unlock()
        for entry in entries {
            entry.pointer.deinitialize(count: Int(entry.length))
            entry.pointer.deallocate()
        }
    }

    /// The report callback.
    ///
    /// Registered per device, the way the reference does it.
    private let reportCallback: IOHIDReportCallback = { ctx, result, sender, type, reportID, report, reportLength in
        guard let ctx else { return }
        var bytes: [UInt8] = []
        if reportLength > 0 {
            bytes = Array(UnsafeBufferPointer(start: report, count: reportLength))
        }
        let source = Unmanaged<A1962InputReportSource>.fromOpaque(ctx).takeUnretainedValue()
        let device = sender.map { Unmanaged<IOHIDDevice>.fromOpaque($0).takeUnretainedValue() }
        source.handleReport(reportID: reportID, type: type.rawValue, bytes: bytes, result: result, from: device)
    }

    /// The value callback registered next to the report callback.
    private let valueCallback: IOHIDValueCallback = { ctx, result, _, value in
        guard let ctx else { return }
        let source = Unmanaged<A1962InputReportSource>.fromOpaque(ctx).takeUnretainedValue()
        source.handleValue(value, result: result)
    }

    /// How many element values arrived.
    private var valueCount = 0

    /// How many raw reports were written out.
    private var rawReportCount = 0

    /// How many input reports arrived that are not touch reports.
    private var nonTouchReports = 0

    private func handleValue(_ value: IOHIDValue, result: IOReturn) {
        valueCount += 1
        guard valueCount <= 20 || valueCount % 200 == 0 else { return }
        let element = IOHIDValueGetElement(value)
        onLog?("value #\(valueCount) result=0x\(String(format: "%X", result)) "
               + "page=0x\(String(format: "%04X", IOHIDElementGetUsagePage(element))) "
               + "usage=0x\(String(format: "%04X", IOHIDElementGetUsage(element))) "
               + "reportID=\(IOHIDElementGetReportID(element)) "
               + "value=\(IOHIDValueGetIntegerValue(value))")
    }

    private func handleReport(reportID: UInt32,
                              type: UInt32,
                              bytes: [UInt8],
                              result: IOReturn,
                              from device: IOHIDDevice?) {
        guard result == kIOReturnSuccess else { return }
        // The preference can change while a device stays connected, so the
        // filter is asked for every report.
        if let filter = deviceFilter, let device, !accepts(device, filter: filter) { return }
        onRawReport?(RawReport(reportID: reportID, type: type, bytes: bytes))
        // The first reports are written out byte for byte: the vendor report
        // of the HID stack is the one route whose layout was never compared
        // with the ATT notification of the capture, and a contact that always
        // carries the same size bytes says the offsets do not line up.
        if rawReportCount < 8 {
            rawReportCount += 1
            let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
            onLog?("raw report #\(rawReportCount) id=\(reportID) len=\(bytes.count) bytes=\(hex)")
        }

        guard type == UInt32(kIOHIDReportTypeInput.rawValue) else { return }
        guard reportID <= 0xFF else { return }

        guard let touch = A1962ReportDecoder.decodeTouch(reportID: UInt8(reportID), payload: bytes) else {
            // Not a touch report.  The voice frames of the remote travel on
            // the same attribute handle, and the audio of this app is taken
            // from the packet capture only - so whether the HID stack hands
            // them out at all decides whether the audio can be read without
            // the capture.  Every one of them is written down until that is
            // measured.
            nonTouchReports += 1
            if nonTouchReports <= 20 || nonTouchReports % 100 == 0 {
                onLog?("report id=0x\(String(format: "%02X", reportID)) len=\(bytes.count) is not a touch report (#\(nonTouchReports))")
            }
            return
        }
        onEvent?(.touch(TouchFrame(contacts: touch.contacts, isPressed: touch.isPressed)))
    }

    // MARK: - Helpers

    /// The biggest input report the device can send.
    static func maxInputReportSize(of device: IOHIDDevice) -> Int {
        guard let value = IOHIDDeviceGetProperty(device, "MaxInputReportSize" as CFString),
              let number = value as? NSNumber else { return 49 }
        return number.intValue
    }
}
