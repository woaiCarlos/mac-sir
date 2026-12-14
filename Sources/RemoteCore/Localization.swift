import Foundation

/// The language the interface is drawn in.
///
/// The app follows the system language: a Chinese system gets Chinese, every
/// other system gets English. There is no in-app language switch.
public enum InterfaceLanguage: String, CaseIterable, Sendable {
    case simplifiedChinese = "zh-Hans"
    case english = "en"

    /// Chinese for a Chinese system, English for everything else.
    public static func matchingSystem(
        preferred: [String] = Locale.preferredLanguages
    ) -> InterfaceLanguage {
        guard let first = preferred.first?.lowercased(), !first.isEmpty else {
            return .english
        }
        return first.hasPrefix("zh") ? .simplifiedChinese : .english
    }
}

/// Looks interface strings up in the bundled translation tables.
///
/// The Chinese sentence is the key. The tables map it to the same text in
/// another language, so an entry that is missing shows the Chinese sentence
/// instead of an empty label, and the Chinese table is a plain identity map.
public enum Localization {

    /// The language the interface is currently drawn in.
    public private(set) static var language: InterfaceLanguage = .matchingSystem()

    private static var tables: [InterfaceLanguage: [String: String]] = [:]

    /// Overrides the language. Only the self-test calls this.
    public static func select(_ language: InterfaceLanguage) {
        self.language = language
    }

    /// The text of `key` in the current language.
    public static func string(_ key: String) -> String {
        table(for: language)[key] ?? key
    }

    /// The text of `key` in the current language, with printf arguments.
    public static func string(_ key: String, _ arguments: [CVarArg]) -> String {
        String(format: table(for: language)[key] ?? key, arguments: arguments)
    }

    /// The keys of one table. Used by the self-test to check coverage.
    public static func keys(for language: InterfaceLanguage) -> [String] {
        Array(table(for: language).keys)
    }

    /// The whole table of one language, for the self-test.
    public static func entries(for language: InterfaceLanguage) -> [String: String] {
        table(for: language)
    }

    static func table(for language: InterfaceLanguage) -> [String: String] {
        if let cached = tables[language] { return cached }
        let loaded = load(language)
        tables[language] = loaded
        return loaded
    }

    static func load(_ language: InterfaceLanguage) -> [String: String] {
        for bundle in candidateBundles() {
            guard let url = bundle.url(
                forResource: language.rawValue,
                withExtension: "strings",
                subdirectory: "Localization"
            ) ?? bundle.url(forResource: language.rawValue, withExtension: "strings") else {
                continue
            }
            guard let data = try? Data(contentsOf: url),
                  let table = try? PropertyListSerialization.propertyList(
                      from: data, options: [], format: nil
                  ) as? [String: String] else {
                continue
            }
            return table
        }
        return [:]
    }

    /// The bundles the tables may live in: the resource bundle SwiftPM builds
    /// next to the executable, then the app bundle itself.
    static func candidateBundles() -> [Bundle] {
        var roots: [URL] = []
        if let resources = Bundle.main.resourceURL { roots.append(resources) }
        roots.append(Bundle.main.bundleURL)
        if let executable = Bundle.main.executableURL?.deletingLastPathComponent() {
            roots.append(executable)
        }
        var bundles: [Bundle] = []
        for root in roots {
            let url = root.appendingPathComponent(resourceBundleName)
            if let bundle = Bundle(url: url) { bundles.append(bundle) }
        }
        bundles.append(Bundle.main)
        return bundles
    }

    /// The name SwiftPM gives the resource bundle of the RemoteCore target.
    static let resourceBundleName = "mac-sir_RemoteCore.bundle"
}

/// Shorthand for a translated interface string.
public func L(_ key: String) -> String {
    Localization.string(key)
}

/// Shorthand for a translated interface string with printf arguments.
public func L(_ key: String, _ arguments: CVarArg...) -> String {
    Localization.string(key, arguments)
}
