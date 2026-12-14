import Foundation
import Combine
import OSLog

/// The user defined mapping from the buttons of the remote to actions.
///
/// The reference implementation stores its mappings in the user defaults under
/// the key "remote-button-mappings-v2"; this implementation uses its own
/// keys so both can live side by side.  The first key holds the plain
/// action of every button, the second one the full mapping: what a tap, a
/// long press and a double click do, and how each of them is delivered.
public final class MappingStore: ObservableObject {

    /// The mapping of every button the user changed.
    @Published public private(set) var mappings: [RemoteButton: ButtonMapping]

    private static let storageKey = "mac-sir.button-mappings"
    private static let gestureStorageKey = "mac-sir.button-mappings-v2"

    /// Where the mappings are kept.  The self check passes its own suite so
    /// it never touches the settings of the installed app.
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mappings = MappingStore.load(from: defaults)
    }

    /// The full mapping of a button, or the default one.
    public func mapping(for button: RemoteButton) -> ButtonMapping {
        mappings[button] ?? Self.defaultMapping(for: button)
    }

    /// The default mapping of every button.
    ///
    /// The default of a button is a pure function of the button, so the
    /// table is built once and read from then on.
    private static let defaultMappings: [RemoteButton: ButtonMapping] = {
        var table: [RemoteButton: ButtonMapping] = [:]
        for button in RemoteButton.allCases {
            table[button] = .default(for: button)
        }
        return table
    }()

    /// The default mapping of a button, out of the table.
    private static func defaultMapping(for button: RemoteButton) -> ButtonMapping {
        defaultMappings[button] ?? .default(for: button)
    }

    /// The plain action of a button: what a tap does.
    public func action(for button: RemoteButton) -> RemoteAction {
        mapping(for: button).tap.action
    }

    /// True when the user changed the mapping of this button.
    public func isCustomised(_ button: RemoteButton) -> Bool {
        mappings[button] != nil
    }

    /// Sets the whole mapping of a button and persists the change.
    public func set(_ mapping: ButtonMapping, for button: RemoteButton) {
        let kept = !mapping.isDefault(for: button)
        if kept {
            mappings[button] = mapping
        } else {
            mappings.removeValue(forKey: button)
        }
        save()
        // What the store really holds after the change, so a mapping that
        // does not do what the window shows can be told apart from one that
        // was never written.
        MappingStore.log.info("mapping \(button.rawValue, privacy: .public) tap=\(mapping.tap.delivery.rawValue, privacy: .public) long=\(mapping.longPress.delivery.rawValue, privacy: .public) double=\(mapping.doubleClick.delivery.rawValue, privacy: .public) triple=\(mapping.tripleClick.delivery.rawValue, privacy: .public) kept=\(kept, privacy: .public) stored=\(self.mappings[button] != nil, privacy: .public)")
    }

    private static let log = Logger(subsystem: "com.mac-sir.app", category: "driver")

    /// Sets only the plain action of a button, keeping its gestures.
    public func set(_ action: RemoteAction, for button: RemoteButton) {
        var mapping = mapping(for: button)
        mapping.tap.action = action
        set(mapping, for: button)
    }

    /// Drops every custom mapping.
    public func reset() {
        mappings.removeAll()
        save()
    }

    /// The configuration of this store plus the given pointer settings.
    public func exportConfiguration(pointer: PointerSettings,
                                    profiles: [AppProfile] = []) -> MappingConfiguration {
        return MappingConfiguration(mappings: mappings,
                                    pointer: pointer,
                                    profiles: profiles)
    }

    /// Replaces every custom mapping with the ones of a configuration.
    ///
    /// A button the document does not carry goes back to its default.
    public func importConfiguration(_ configuration: MappingConfiguration) {
        mappings = configuration.buttonMappings()
        save()
    }


    private func save() {
        let payload = mappings.reduce(into: [String: ButtonMapping]()) { result, entry in
            result[entry.key.rawValue] = entry.value
        }
        if let data = try? JSONEncoder().encode(payload) {
            defaults.set(data, forKey: MappingStore.gestureStorageKey)
        }
    }

    private static func load(from defaults: UserDefaults) -> [RemoteButton: ButtonMapping] {
        // The full mapping wins.
        if let data = defaults.data(forKey: gestureStorageKey),
           let payload = try? JSONDecoder().decode([String: ButtonMapping].self, from: data) {
            var result: [RemoteButton: ButtonMapping] = [:]
            for (key, mapping) in payload {
                if let button = RemoteButton(rawValue: key) {
                    result[button] = mapping
                }
            }
            return result
        }
        // The first version of the store only kept the plain action.
        guard let data = defaults.data(forKey: storageKey),
              let payload = try? JSONDecoder().decode([String: RemoteAction].self, from: data) else {
            return [:]
        }
        var result: [RemoteButton: ButtonMapping] = [:]
        for (key, action) in payload {
            if let button = RemoteButton(rawValue: key) {
                result[button] = ButtonMapping(action: action)
            }
        }
        return result
    }
}
