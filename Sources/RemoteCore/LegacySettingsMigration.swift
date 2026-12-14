import Foundation

/// Moves the settings of the app from its old name to the new one.
///
/// The bundle identifier and the prefix of every key both carried the old
/// name, so a plain rename would leave the user without a single setting they
/// had configured.  The copy happens once: a marker in the new domain says it
/// is done, and the old domain is left alone, so a build of the old name
/// still finds what it expects.
public enum LegacySettingsMigration {

    /// The bundle identifier the app used to be signed with.
    public static let oldDomain = "local.appletv.a1962remote"

    /// The prefix the keys used to carry.
    public static let oldPrefix = "a1962remote."

    /// The prefix the keys carry now.
    public static let newPrefix = "mac-sir."

    /// The key that says the copy has happened.
    public static let doneKey = "mac-sir.settingsMovedFromOldName"

    /// Copies what the old domain holds into the new one and returns how many
    /// keys were copied.
    ///
    /// A key the new domain already holds is left alone, so a second run can
    /// never overwrite a setting the user changed in between.  Keys of the
    /// system domains are not the app's to move.
    ///
    /// The marker is set only when the old domain could be read: a domain
    /// that is not there (or cannot be read) leaves the copy open, so the
    /// next start tries again.
    @discardableResult
    public static func run(defaults: UserDefaults = .standard,
                           oldDomain: String = LegacySettingsMigration.oldDomain,
                           newDomain: String? = Bundle.main.bundleIdentifier) -> Int {
        guard !defaults.bool(forKey: doneKey) else { return 0 }
        let existing = newDomain.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
        var moved = 0
        // persistentDomain, not dictionaryRepresentation: the latter hands
        // out the global and the registration domain as well, and copying
        // those into the app would shadow the system preferences.
        if let old = UserDefaults(suiteName: oldDomain),
           let stored = old.persistentDomain(forName: oldDomain) {
            for (key, value) in stored {
                guard !key.hasPrefix("NS"), !key.hasPrefix("Apple") else { continue }
                let newKey = key.hasPrefix(oldPrefix)
                    ? newPrefix + key.dropFirst(oldPrefix.count)
                    : key
                guard existing[newKey] == nil else { continue }
                defaults.set(value, forKey: newKey)
                moved += 1
            }
            // The old domain was read: the copy is done and the marker may
            // be set.  A domain that could not be read leaves the marker
            // alone, so the next start tries again.
            defaults.set(true, forKey: doneKey)
        }
        return moved
    }
}
