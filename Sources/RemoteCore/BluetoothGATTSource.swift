import Foundation
import CoreBluetooth

/// Receives the A1962 vendor reports over the remote's own BLE HID-over-GATT
/// channel.
///
/// Status: this is NOT the route that works on macOS for the A1962 touch
/// surface.  The remote advertises the reports over GATT, but macOS keeps the
/// HID connection itself, and a second GATT client cannot take the link while
/// it does.
///
/// The touch reports reach the macOS HID stack instead and are read with
/// IOHIDManagerRegisterInputReportCallback - see A1962InputReportSource.swift.
/// A HID-over-GATT client of our own would also have to reimplement the
/// reassembly of the fragmented reports; see BLEHIDReassembler.swift.
///
/// This client is kept as a probe: it is complete, but the radio link could
/// not be established while macOS holds the HID connection, so it is
/// unverified against real hardware.
public final class BluetoothGATTSource: NSObject {

    public enum State: Equatable {
        case idle
        case scanning
        case connecting(String)
        case discovering(String)
        case streaming(String)
        case failed(String)
    }

    /// Standard BLE HID service.
    public static let hidServiceUUID = CBUUID(string: "1812")
    /// Standard BLE HID report characteristic.
    public static let reportCharacteristicUUID = CBUUID(string: "2A4D")
    /// HID report reference descriptor: [reportID, reportType].
    public static let reportReferenceDescriptorUUID = CBUUID(string: "2908")

    /// The input-enable byte the reference writes (SiriRemoteGATTInputEnable.payload).
    public static let inputEnablePayload = Data([0xAF])

    /// The A1962 button bit order, derived from the HID report descriptor.
    ///
    /// Bit i of the 0xFA input report corresponds to the i-th Input_Button
    /// element of the consumer control instance, in descriptor order. Note
    /// that the 6th element lives on the generic desktop page, not on the
    /// consumer page.
    ///
    /// Cross checked against real captures: touchpad presses produced mask
    /// 0x80 (bit 7 = 8th element), Siri 0x10 (bit 4 = 5th element),
    /// TV/Home 0x01 (bit 0 = 1st element) and Menu 0x20 (bit 5 = 6th element).
    public static let buttonMaskOrder: [HIDUsageKey] = [
        HIDUsageKey(usagePage: 0x0C, usage: 0x60),   // TV / Home
        HIDUsageKey(usagePage: 0x0C, usage: 0xE9),   // Volume Up
        HIDUsageKey(usagePage: 0x0C, usage: 0xEA),   // Volume Down
        HIDUsageKey(usagePage: 0x0C, usage: 0xCD),   // Play / Pause
        HIDUsageKey(usagePage: 0x0C, usage: 0x04),   // Siri
        HIDUsageKey(usagePage: 0x01, usage: 0x86),   // Menu
        HIDUsageKey(usagePage: 0x0C, usage: 0x30),   // TV Power
        HIDUsageKey(usagePage: 0x0C, usage: 0x80),   // Select (touchpad click)
    ]

    public var onEvent: ((RemoteEvent) -> Void)?
    public var onStateChange: ((State) -> Void)?
    public var onLog: ((String) -> Void)?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var reportCharacteristics: [CBCharacteristic] = []
    private var inputReportIDs: Set<UInt8> = []
    private var buttonStates = [Int: Bool]()

    public override init() { super.init() }

    public func start() {
        setvbuf(stdout, nil, _IOLBF, 0)
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: false])
        updateState(.idle)
    }

    public func stop() {
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
        central.stopScan()
        peripheral = nil
        reportCharacteristics = []
        inputReportIDs = []
        updateState(.idle)
    }

    /// Starts a scan for peripherals that advertise a BLE HID service.
    public func scan() {
        guard central.state == .poweredOn else { return }
        updateState(.scanning)
        central.scanForPeripherals(withServices: [Self.hidServiceUUID],
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    private func updateState(_ state: State) {
        onStateChange?(state)
    }

    private func log(_ message: String) {
        onLog?(message)
    }

    /// Parses a HID report reference descriptor: [reportID, reportType].
    /// reportType 1 = Input, 2 = Output, 3 = Feature.
    public static func parseReportReference(_ data: Data) -> (reportID: UInt8, reportType: UInt8)? {
        guard data.count >= 2 else { return nil }
        return (data[data.startIndex], data[data.startIndex + 1])
    }

    /// Maps a button mask byte onto logical buttons using the descriptor order.
    public static func buttons(inMask mask: UInt8) -> [(button: RemoteButton, usage: HIDUsageKey)] {
        var result: [(RemoteButton, HIDUsageKey)] = []
        for (index, key) in buttonMaskOrder.enumerated() {
            let bit = UInt8(1) << UInt8(index)
            guard mask & bit != 0 else { continue }
            result.append((A1962UsageMap.button(for: key), key))
        }
        return result
    }
}

extension BluetoothGATTSource: CBCentralManagerDelegate {

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        log("central state: \(central.state)")
        if central.state == .poweredOn { scan() }
    }

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = peripheral.name ?? "-"
        log("discovered \(peripheral.identifier) name=\(name) rssi=\(RSSI)")
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        updateState(.connecting(peripheral.identifier.uuidString))
        central.connect(peripheral, options: nil)
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        log("connected \(peripheral.identifier)")
        updateState(.discovering(peripheral.identifier.uuidString))
        peripheral.discoverServices([Self.hidServiceUUID])
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let reason = error?.localizedDescription ?? "unknown"
        log("connect failed: \(reason)")
        updateState(.failed(reason))
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        log("disconnected \(peripheral.identifier)")
        updateState(.failed(error?.localizedDescription ?? "disconnected"))
    }
}

extension BluetoothGATTSource: CBPeripheralDelegate {

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            log("service discovery failed: \(error.localizedDescription)")
            updateState(.failed(error.localizedDescription))
            return
        }
        for service in peripheral.services ?? [] {
            log("service \(service.uuid)")
            peripheral.discoverCharacteristics([Self.reportCharacteristicUUID], for: service)
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            log("characteristic discovery failed: \(error.localizedDescription)")
            return
        }
        for characteristic in service.characteristics ?? [] {
            log("characteristic \(characteristic.uuid) props=\(characteristic.properties.rawValue)")
            reportCharacteristics.append(characteristic)
            peripheral.discoverDescriptors(for: characteristic)
            if characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate) {
                peripheral.setNotifyValue(true, for: characteristic)
            }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverDescriptorsFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            log("descriptor discovery failed: \(error.localizedDescription)")
            return
        }
        for descriptor in characteristic.descriptors ?? [] {
            guard descriptor.uuid == Self.reportReferenceDescriptorUUID else { continue }
            peripheral.readValue(for: descriptor)
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor descriptor: CBDescriptor, error: Error?) {
        guard let data = descriptor.value as? Data else { return }
        guard let reference = Self.parseReportReference(data) else {
            log("bad report reference: \(data.map { String(format: "%02X", $0) }.joined())")
            return
        }
        log("report reference id=0x\(String(format: "%02X", reference.reportID)) type=\(reference.reportType)")
        if reference.reportType == 1 {
            inputReportIDs.insert(reference.reportID)
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            log("notification error: \(error.localizedDescription)")
            return
        }
        guard let data = characteristic.value else { return }
        handleReport(data)
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            log("write failed: \(error.localizedDescription)")
            return
        }
        log("input stream enabled (wrote \(Self.inputEnablePayload.map { String(format: "%02X", $0) }.joined()))")
        updateState(.streaming(peripheral.identifier.uuidString))
    }

    /// Switches the input stream on by writing the single 0xAF byte.
    public func enableInputStream() {
        guard let peripheral, let characteristic = reportCharacteristics.first else { return }
        let type: CBCharacteristicWriteType = characteristic.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        peripheral.writeValue(Self.inputEnablePayload, for: characteristic, type: type)
    }

    private func handleReport(_ data: Data) {
        let payload = Array(data)
        guard let first = payload.first else { return }

        // The vendor reports are told apart by their length and not by their
        // first byte: the first byte of a touch report is its report id,
        // which doubles as the number of contacts, so it cannot select the
        // decoder - a 13 byte touch report would otherwise be mistaken for
        // the 25 byte IMU report of the reference and dropped.
        if A1962ReportDecoder.touchPayloadLengths.contains(payload.count) {
            guard let touch = A1962ReportDecoder.decodeTouch(payload: payload) else { return }
            onEvent?(.touch(TouchFrame(contacts: touch.contacts, isPressed: touch.isPressed)))
            return
        }

        switch first {
        case 0xFA where payload.count >= 2:
            let mask = payload[1]
            let pressed = mask != 0
            for entry in Self.buttons(inMask: mask) {
                onEvent?(.button(entry.button, pressed: pressed, usage: entry.usage))
            }

        default:
            break
        }
    }
}