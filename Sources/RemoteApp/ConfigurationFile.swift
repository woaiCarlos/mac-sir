import AppKit
import UniformTypeIdentifiers
import RemoteCore

/// Reads and writes the mapping configuration through the system panels.
@MainActor
enum ConfigurationFile {

    /// Asks for a place and writes the configuration.
    static func export(_ configuration: MappingConfiguration) throws -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "mac-sir-mapping.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        try MappingConfigurationCodec.encode(configuration).write(to: url, options: .atomic)
        return url
    }

    /// Asks for a file and reads the configuration.
    static func importConfiguration() throws -> MappingConfiguration? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return try MappingConfigurationCodec.decode(Data(contentsOf: url))
    }

    /// Writes a timestamped backup into the app's own folder, so an import
    /// can always be undone.
    static func backup(_ configuration: MappingConfiguration) throws -> URL {
        try BackupStore.default().write(configuration)
    }
}
