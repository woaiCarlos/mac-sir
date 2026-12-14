import Foundation
import Combine

/// The mappings of one application.
public struct AppProfile: Codable, Equatable, Sendable, Identifiable {

    /// The bundle identifier of the application.
    public var bundleID: String

    /// The name the settings window shows.
    public var name: String

    /// The mappings of this profile, keyed by the raw value of the button.
    public var mappings: [String: ButtonMapping]

    public var id: String { bundleID }

    public init(bundleID: String, name: String, mappings: [RemoteButton: ButtonMapping] = [:]) {
        self.bundleID = bundleID
        self.name = name
        self.mappings = AppProfile.keyed(mappings)
    }

    /// The mappings with their buttons, dropping keys this build does not know.
    public func buttonMappings() -> [RemoteButton: ButtonMapping] {
        var result: [RemoteButton: ButtonMapping] = [:]
        for (key, mapping) in mappings {
            if let button = RemoteButton(rawValue: key) {
                result[button] = mapping
            }
        }
        return result
    }

    static func keyed(_ mappings: [RemoteButton: ButtonMapping]) -> [String: ButtonMapping] {
        mappings.reduce(into: [String: ButtonMapping]()) { result, entry in
            result[entry.key.rawValue] = entry.value
        }
    }
}

/// The mapping profiles of the applications the user configured.
///
/// A profile only carries the buttons it overrides: every other button keeps
/// the global mapping, so a profile can be as small as one entry.
public final class AppProfileStore: ObservableObject {

    /// Every profile, sorted by name.
    @Published public private(set) var profiles: [AppProfile]

    private static let storageKey = "mac-sir.app-profiles-v1"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        profiles = AppProfileStore.load(from: defaults)
    }

    /// The profile of an application, or nil when it has none.
    public func profile(for bundleID: String) -> AppProfile? {
        profiles.first { $0.bundleID == bundleID }
    }

    /// Adds a profile, or replaces the one with the same bundle identifier.
    public func set(_ profile: AppProfile) {
        if let index = profiles.firstIndex(where: { $0.bundleID == profile.bundleID }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        sort()
        save()
    }

    /// Removes the profile of an application.
    public func remove(bundleID: String) {
        profiles.removeAll { $0.bundleID == bundleID }
        save()
    }

    /// Replaces every profile, for an imported configuration.
    public func replaceAll(_ profiles: [AppProfile]) {
        self.profiles = profiles
        sort()
        save()
    }

    /// The mapping of a button inside a profile; nil when the profile does
    /// not override it.
    ///
    /// The table is keyed by the raw value of the button and every raw
    /// value belongs to exactly one button, so the entry of this button is
    /// looked up directly instead of rebuilding the whole table of buttons.
    public func mapping(for button: RemoteButton, bundleID: String) -> ButtonMapping? {
        profile(for: bundleID)?.mappings[button.rawValue]
    }

    /// Sets or removes the mapping of a button inside a profile.
    public func setMapping(_ mapping: ButtonMapping?,
                           for button: RemoteButton,
                           bundleID: String) {
        guard var profile = profile(for: bundleID) else { return }
        var mappings = profile.buttonMappings()
        mappings[button] = mapping
        profile.mappings = AppProfile.keyed(mappings)
        set(profile)
    }

    /// Drops every override of a profile, keeping the profile itself.
    public func clearMappings(bundleID: String) {
        guard var profile = profile(for: bundleID) else { return }
        profile.mappings = [:]
        set(profile)
    }

    /// The mapping a button uses while an application is in front: the entry
    /// of its profile, otherwise the global mapping.
    public func resolve(_ global: ButtonMapping,
                        for button: RemoteButton,
                        bundleID: String?) -> ButtonMapping {
        guard let bundleID, let override = mapping(for: button, bundleID: bundleID) else {
            return global
        }
        return override
    }

    private func sort() {
        profiles.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: AppProfileStore.storageKey)
        }
    }

    private static func load(from defaults: UserDefaults) -> [AppProfile] {
        guard let data = defaults.data(forKey: storageKey),
              let payload = try? JSONDecoder().decode([AppProfile].self, from: data) else {
            return []
        }
        return payload.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
