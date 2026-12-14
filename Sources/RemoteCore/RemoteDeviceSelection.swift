import Combine
import Foundation

/// One remote the app has seen (feature A16).
///
/// The identity is built from the properties the HID stack exposes: the
/// product id, the product name, the serial number and the unique ids macOS
/// assigns.  This app has always identified a remote by its serial number,
/// then its unique id, then its product; the reference builds a prefixed
/// identifier and keeps a strictly normalized Bluetooth address next to it.
/// Both forms are kept, so a preference written by either one still matches.
public struct RemoteDeviceIdentity: Equatable, Sendable, Hashable, Identifiable {

    /// or for an A1962.
    public let productID: Int

    /// The product name macOS reports, empty when it reports none.
    public let productName: String

    /// The serial number macOS reports, empty when it reports none.
    public let serialNumber: String

    /// The unique id macOS reports, empty when it reports none.
    public let uniqueID: String

    /// The unique id of the physical device macOS reports
    /// (`PhysicalDeviceUniqueID`), empty when it reports none.  This is the
    /// property the reference builds its identifier from.
    public let physicalUniqueID: String

    /// The Bluetooth address macOS reports (`DeviceAddress`), empty when it
    /// reports none.
    public let bluetoothAddress: String

    public init(productID: Int,
                productName: String = "",
                serialNumber: String = "",
                uniqueID: String = "",
                physicalUniqueID: String = "",
                bluetoothAddress: String = "") {
        self.productID = productID
        self.productName = productName
        self.serialNumber = serialNumber
        self.uniqueID = uniqueID
        self.physicalUniqueID = physicalUniqueID
        self.bluetoothAddress = bluetoothAddress
    }

    /// The stable identifier of the device: the serial number when there is
    /// one, the unique id otherwise, and the product as the last resort.
    ///
    /// Stored preferences use it, so it must not change.
    public var id: String {
        if !serialNumber.isEmpty { return serialNumber }
        if !uniqueID.isEmpty { return uniqueID }
        return "\(productID):\(productName)"
    }

    /// The identifier the reference builds: `serial:` and the serial number,
    /// `physical:` and the unique id of the physical device, and
    /// `fallback:` with the product id and the lowercased product name as
    /// the last resort.
    ///
    /// Every part is trimmed first, and a part that is empty after trimming
    /// counts as missing - the reference's `DeviceIdentity.normalized`.
    public var originalID: String {
        if let serial = Self.normalized(serialNumber) { return "serial:" + serial }
        let unique = physicalUniqueID.isEmpty ? uniqueID : physicalUniqueID
        if let unique = Self.normalized(unique) { return "physical:" + unique }
        let name = productName.isEmpty ? "Siri Remote" : productName
        return "fallback:\(productID):\(name.lowercased())"
    }

    /// The Bluetooth address the way the reference normalizes it, or nil when
    /// the device reports none that is one.
    ///
    /// The reference falls back to the unique id when the address property is
    /// missing, and keeps whatever passes the same test.
    public var normalizedBluetoothAddress: String? {
        if let address = Self.normalizedBluetoothAddress(bluetoothAddress) { return address }
        let unique = physicalUniqueID.isEmpty ? uniqueID : physicalUniqueID
        return Self.normalizedBluetoothAddress(unique)
    }

    /// Every identifier this device answers to: the one this app has always
    /// used, the one the reference builds, and the normalized address.
    public var identityForms: [String] {
        var forms = [id, originalID]
        if let address = normalizedBluetoothAddress { forms.append(address) }
        return forms
    }

    /// A property the way the reference reads it: without the whitespace
    /// around it, and nil when nothing is left.
    public static func normalized(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// A Bluetooth address the way the reference normalizes it: `-` becomes
    /// `:`, everything is upper case, and it has to be six groups of exactly
    /// two characters - anything else is not an address.
    public static func normalizedBluetoothAddress(_ raw: String) -> String? {
        let unified = raw.replacingOccurrences(of: "-", with: ":").uppercased()
        let groups = unified.split(separator: ":", omittingEmptySubsequences: false)
        guard groups.count == 6, groups.allSatisfy({ $0.count == 2 }) else { return nil }
        return groups.joined(separator: ":")
    }

    /// What the settings show.
    public var title: String {
        let name = productName.isEmpty ? "Siri Remote" : productName
        return serialNumber.isEmpty ? name : "\(name)（\(serialNumber)）"
    }
}

/// Which remote drives the Mac when several are connected.
public struct RemoteDevicePreference: Sendable, Equatable {

    /// The identifier of the remote the user picked, or nil when every
    /// connected remote may drive the Mac - which is what the app did before
    /// this setting existed.
    public var preferredDeviceID: String?

    public init(preferredDeviceID: String? = nil) {
        self.preferredDeviceID = preferredDeviceID
    }

    /// Whether every remote is allowed.
    public var isAutomatic: Bool { preferredDeviceID == nil }
}

/// Applies a preference to the remotes that are connected.
public enum RemoteDeviceSelection {

    /// Whether a device may be used.
    ///
    /// Without a preference every device is accepted.  With one only the
    /// device that carries the identifier is: a user who picked a remote does
    /// not want another one to move the pointer, and silently falling back
    /// would make the choice meaningless.
    public static func accepts(_ device: RemoteDeviceIdentity,
                               preference: RemoteDevicePreference) -> Bool {
        guard let preferred = preference.preferredDeviceID else { return true }
        return device.identityForms.contains(preferred)
    }

    /// The device a preference points at, or nil when it is not connected.
    public static func selected(from devices: [RemoteDeviceIdentity],
                                preference: RemoteDevicePreference) -> RemoteDeviceIdentity? {
        guard let preferred = preference.preferredDeviceID else { return devices.first }
        return devices.first { $0.identityForms.contains(preferred) }
    }

    /// What the settings show for the current state.
    public static func summary(devices: [RemoteDeviceIdentity],
                               preference: RemoteDevicePreference) -> String {
        if preference.isAutomatic {
            return devices.isEmpty ? L("没有已连接的遥控器") : L("自动（%lld 台已连接）", devices.count)
        }
        guard let preferred = preference.preferredDeviceID else { return L("自动") }
        if let device = devices.first(where: { $0.identityForms.contains(preferred) }) {
            return L("只使用 %@", device.title)
        }
        return L("首选遥控器（%@）没有连接，其它遥控器也不会生效", preferred)
    }
}

/// Reads and writes the device preference.
///
/// Stored on its own, not inside the pointer settings: those are part of the
/// exported configuration document, and adding a field there would make old
/// exports unreadable.
public enum RemoteDevicePreferenceStorage {

    public static let key = "mac-sir.device.preferred"

    public static func load(from defaults: UserDefaults = .standard) -> RemoteDevicePreference {
        let stored = defaults.string(forKey: key)
        return RemoteDevicePreference(preferredDeviceID: stored?.isEmpty == false ? stored : nil)
    }

    public static func save(_ preference: RemoteDevicePreference, to defaults: UserDefaults = .standard) {
        defaults.set(preference.preferredDeviceID, forKey: key)
    }
}

/// The device preference as an observable object.
public final class RemoteDevicePreferenceStore: ObservableObject {

    @Published public var settings: RemoteDevicePreference {
        didSet { RemoteDevicePreferenceStorage.save(settings) }
    }

    public init() {
        settings = RemoteDevicePreferenceStorage.load()
    }
}
