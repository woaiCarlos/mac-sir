import Foundation

/// The mapping configuration as one document.
///
/// The document carries the buttons the user changed and the pointer
/// settings, so a configuration can be exported, kept as a backup and
/// imported again.
public struct MappingConfiguration: Codable, Equatable, Sendable {

    /// The version of the document format.
    public var version: Int

    /// The mapping of every button the user changed, keyed by the raw value
    /// of the button.
    public var mappings: [String: ButtonMapping]

    /// The pointer and edge scroll settings.
    public var pointer: PointerSettings

    /// The per application mapping profiles.
    public var profiles: [AppProfile]

    /// The format version this build writes.
    public static let currentVersion = 1

    public init(mappings: [RemoteButton: ButtonMapping],
                pointer: PointerSettings,
                profiles: [AppProfile] = []) {
        version = MappingConfiguration.currentVersion
        self.mappings = mappings.reduce(into: [String: ButtonMapping]()) { result, entry in
            result[entry.key.rawValue] = entry.value
        }
        self.pointer = pointer
        self.profiles = profiles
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
}

/// Reads and writes the configuration document.
public enum MappingConfigurationCodec {

    /// Why a document could not be read.
    public enum Failure: LocalizedError, Equatable {
        /// The file is not a configuration of this app.
        case unreadable
        /// The file was written by a newer build.
        case newerVersion(Int)

        public var errorDescription: String? {
            switch self {
            case .unreadable:
                return L("这个文件不是本 app 的映射配置。")
            case let .newerVersion(version):
                return L("配置文件的格式版本（%lld）比本 app 支持的（%lld）新。", version, MappingConfiguration.currentVersion)
            }
        }
    }

    public static func encode(_ configuration: MappingConfiguration) throws -> Data {
        let encoder = JSONEncoder()
        // Sorted keys keep two exports of the same configuration identical.
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(configuration)
    }

    public static func decode(_ data: Data) throws -> MappingConfiguration {
        guard let configuration = try? JSONDecoder().decode(MappingConfiguration.self, from: data) else {
            throw Failure.unreadable
        }
        guard configuration.version <= MappingConfiguration.currentVersion else {
            throw Failure.newerVersion(configuration.version)
        }
        return configuration
    }
}
