import Foundation

/// One backup in the folder of the app.
public struct BackupEntry: Identifiable {

    public let url: URL
    public let name: String
    public let created: Date
    public let size: Int

    public var id: URL { url }

    public init(url: URL, name: String, created: Date, size: Int) {
        self.url = url
        self.name = name
        self.created = created
        self.size = size
    }

    /// The lock that guards the cached formatter.
    ///
    /// The list asks for the summary of every row on every repaint, and the
    /// rows are drawn on the main thread, but a backup can be written from
    /// anywhere.
    private static let formatterLock = NSLock()

    /// The formatter of the current locale, and the locale and the time
    /// zone it was built for.
    ///
    /// The formatter is built once per locale and time zone: a user who
    /// changes the language or the time zone of the system gets the dates
    /// of the new ones, and a user who does not gets the very same text as
    /// before.
    private static var cachedFormatter: DateFormatter?
    private static var cachedLocale: Locale?
    private static var cachedTimeZone: TimeZone?

    /// The date, in the locale of the system.
    ///
    /// The formatter is used under the lock, so two threads that ask at the
    /// same time get the same text.
    private static func dateString(from date: Date) -> String {
        formatterLock.lock()
        defer { formatterLock.unlock() }
        let current = Locale.current
        let zone = TimeZone.current
        let formatter: DateFormatter
        if let cached = cachedFormatter, cachedLocale == current, cachedTimeZone == zone {
            formatter = cached
        } else {
            let fresh = DateFormatter()
            fresh.dateFormat = "yyyy-MM-dd HH:mm:ss"
            fresh.locale = current
            cachedFormatter = fresh
            cachedLocale = current
            cachedTimeZone = zone
            formatter = fresh
        }
        return formatter.string(from: date)
    }

    /// The date and the size, for the list.
    public var summary: String {
        let size = size >= 1024 ? String(format: "%.1f KB", Double(size) / 1024) : "\(size) B"
        return "\(Self.dateString(from: created)) · \(size)"
    }
}

/// The backups of the mapping configuration.
///
/// Every import and every restore writes one first, so a wrong file can
/// always be undone - and the list makes the old ones reachable.
public struct BackupStore {

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// The folder of the app: ~/Library/Application Support/mac-sir/backups.
    public static func `default`() -> BackupStore {
        let base = try? FileManager.default.url(for: .applicationSupportDirectory,
                                                in: .userDomainMask,
                                                appropriateFor: nil,
                                                create: true)
        let root = base ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return BackupStore(directory: root.appendingPathComponent("mac-sir/backups", isDirectory: true))
    }

    /// The locale every backup name is written in.
    ///
    /// The name of a backup is a date and a time of the Gregorian calendar,
    /// not of the calendar of the system: a locale with another calendar
    /// would write a year nobody can read.  It is a constant of its own so
    /// that a test can tell it from the locale of the system, which on a
    /// machine with the Gregorian calendar gives the very same text.
    public static let nameLocale = Locale(identifier: "en_US_POSIX")

    /// The date and the time a backup of `date` is named after.
    ///
    /// Only the locale is set, the time stays the local time: a name in
    /// UTC would sort the backups of the day in another order than the
    /// clock of the user shows.  The locale is a parameter so that the name
    /// can be checked for a calendar this machine does not use.
    public static func stamp(for date: Date, locale: Locale = BackupStore.nameLocale) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = locale
        return formatter.string(from: date)
    }

    /// Writes a backup.  Two backups in the same second get a counter, so
    /// nothing is ever overwritten.
    @discardableResult
    public func write(_ configuration: MappingConfiguration, at date: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = Self.stamp(for: date)
        var url = directory.appendingPathComponent("mapping-\(stamp).json")
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("mapping-\(stamp)-\(counter).json")
            counter += 1
        }
        try MappingConfigurationCodec.encode(configuration).write(to: url, options: .atomic)
        return url
    }

    /// The backups, newest first.  Files that are not JSON are ignored, and
    /// a folder that does not exist yet is simply empty.
    public func list() throws -> [BackupEntry] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let urls = try FileManager.default.contentsOfDirectory(at: directory,
                                                               includingPropertiesForKeys: [.contentModificationDateKey,
                                                                                           .fileSizeKey],
                                                               options: [.skipsHiddenFiles])
        return urls
            .filter { $0.pathExtension.lowercased() == "json" }
            .compactMap { url in
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                guard let created = values?.contentModificationDate, let size = values?.fileSize else { return nil }
                return BackupEntry(url: url, name: url.lastPathComponent, created: created, size: size)
            }
            .sorted { $0.created > $1.created }
    }

    /// Reads a backup.
    public func load(_ entry: BackupEntry) throws -> MappingConfiguration {
        try MappingConfigurationCodec.decode(Data(contentsOf: entry.url))
    }

    /// Removes a backup.
    public func delete(_ entry: BackupEntry) throws {
        try FileManager.default.removeItem(at: entry.url)
    }
}
