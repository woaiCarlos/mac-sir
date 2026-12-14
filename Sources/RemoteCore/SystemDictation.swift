import CoreGraphics
import Foundation

/// The key combination that starts dictation in the dictation app or input
/// method the user works with.
///
/// macOS offers several triggers - a double tap of a modifier, a key
/// combination, a dedicated key - and which one works depends on the app, so
/// the combination is recorded instead of guessed.  This is what the reference
/// does as well:  "check the voice shortcut in your dictation app's settings,
/// then record the same keys here".
public struct SystemDictationShortcut: Sendable, Equatable, Codable {

    public var code: CGKeyCode
    public var modifiers: [ModifierKey]

    public init(code: CGKeyCode, modifiers: [ModifierKey]) {
        self.code = code
        self.modifiers = ModifierKey.displayOrder.filter { modifiers.contains($0) }
    }

    /// The title of the combination, in the macOS order.
    public var title: String {
        ShortcutFormatter.shortcutTitle(code: code, modifiers: modifiers)
    }

    /// The action that presses this combination.
    public var action: RemoteAction {
        .shortcutAction(code: code, modifiers: modifiers)
    }
}

/// Reads and writes the recorded dictation shortcut.
public enum SystemDictationShortcutStorage {

    public static let key = "mac-sir.dictation.shortcut"

    public static func load(from defaults: UserDefaults = .standard) -> SystemDictationShortcut? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(SystemDictationShortcut.self, from: data)
    }

    public static func save(_ shortcut: SystemDictationShortcut?,
                            to defaults: UserDefaults = .standard) {
        guard let shortcut else {
            defaults.removeObject(forKey: key)
            return
        }
        guard let data = try? JSONEncoder().encode(shortcut) else { return }
        defaults.set(data, forKey: key)
    }
}

/// The microphone macOS Dictation uses.
///
/// The dictation input method reads two keys of this preference domain, and
/// the reference writes the same two keys so dictation listens to its virtual
/// microphone.  Both keys are read before anything is written, so the choice
/// can be undone.
public enum SystemDictationPreferences {

    public static let domain = "com.apple.speech.recognition.AppleSpeechRecognition.prefs"
    public static let identifierKey = "DictationIMMicrophoneIdentifier"
    public static let nameKey = "DictationIMMicrophoneName"

    public struct Microphone: Sendable, Equatable, Codable {
        public let identifier: String
        public let name: String

        public init(identifier: String, name: String) {
            self.identifier = identifier
            self.name = name
        }
    }

    /// The microphone dictation uses now, or nil when it cannot be read.
    public static func currentMicrophone() -> Microphone? {
        guard let dictionary = export(),
              let identifier = dictionary[identifierKey] as? String else { return nil }
        let name = dictionary[nameKey] as? String ?? identifier
        return Microphone(identifier: identifier, name: name)
    }

    /// Points dictation at a microphone.
    @discardableResult
    public static func selectMicrophone(identifier: String,
                                        name: String) -> (succeeded: Bool, message: String) {
        let identifierWrite = write(key: identifierKey, value: identifier)
        guard identifierWrite.succeeded else { return identifierWrite }
        return write(key: nameKey, value: name)
    }

    /// The whole preference domain, read through `defaults export`.
    static func export() -> [String: Any]? {
        let result = run(["export", domain, "-"])
        guard result.succeeded, let data = result.output.data(using: .utf8) else { return nil }
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) else {
            return nil
        }
        return plist as? [String: Any]
    }

    static func write(key: String, value: String) -> (succeeded: Bool, message: String) {
        let result = run(["write", domain, key, value])
        return (result.succeeded, result.succeeded ? "" : result.output)
    }

    private static func run(_ arguments: [String]) -> (succeeded: Bool, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        process.arguments = arguments
        // Two pipes: a warning on stderr must not end up inside the plist.
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            return (false, L("无法运行 defaults：%@", error.localizedDescription))
        }
        // Read before waiting: a child that fills the pipe would block for
        // ever while the parent waits for it to exit.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let succeeded = process.terminationStatus == 0
        if succeeded {
            return (true, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let message = String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (false, message.isEmpty ? String(decoding: data, as: UTF8.self) : message)
    }
}

/// Remembers the microphone dictation used before this app changed it, so the
/// change can be undone - also after a restart.
public enum SystemDictationRestoreStorage {

    public static let key = "mac-sir.dictation.previousMicrophone"

    public static func load(from defaults: UserDefaults = .standard) -> SystemDictationPreferences.Microphone? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(SystemDictationPreferences.Microphone.self, from: data)
    }

    public static func save(_ microphone: SystemDictationPreferences.Microphone?,
                            to defaults: UserDefaults = .standard) {
        guard let microphone else {
            defaults.removeObject(forKey: key)
            return
        }
        guard let data = try? JSONEncoder().encode(microphone) else { return }
        defaults.set(data, forKey: key)
    }
}
