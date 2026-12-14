import Foundation

/// State of the privileged capture daemon.
///
/// The daemon writes a small JSON file next to its socket. The app reads it
/// to tell the user whether the capture actually works - the socket alone
/// does not prove anything, because the daemon accepts connections even when
/// the capture tool failed to start.
public struct HCIDaemonStatus: Codable, Equatable, Sendable {

    /// What the capture tool is doing.
    public enum ToolState: String, Codable, Sendable {
        /// The tool is being started.
        case starting
        /// The tool runs and delivers packets.
        case running
        /// The tool ran and stopped again.
        case exited
        /// No capture tool was found.
        case missing
        /// Nobody needs the capture: the daemon waits for a client to ask.
        case standby
    }

    /// The state of the capture tool.
    public var toolState: ToolState

    /// The last message of the tool - its error output, for example.
    public var detail: String

    /// How many HCI packets the daemon has forwarded.
    public var packetCount: Int

    /// How many HID reports were decoded out of them.
    public var reportCount: Int

    /// When the status was written.
    public var updatedAt: Date

    /// The version of the client-to-daemon protocol the daemon speaks.
    ///
    /// Absent in the status of a daemon that predates on-demand capture, which
    /// is how the app tells an old daemon from a new one.
    public var protocolVersion: Int?

    /// How long the capture tool needed from its start to its first packet,
    /// in milliseconds, for the last run that delivered one.
    ///
    /// Absent when the daemon has not started the tool yet, or is older than
    /// this field.
    public var lastStartupMs: Int?

    public init(toolState: ToolState,
                detail: String = "",
                packetCount: Int = 0,
                reportCount: Int = 0,
                protocolVersion: Int? = HCIDaemonStatus.currentProtocolVersion,
                lastStartupMs: Int? = nil,
                updatedAt: Date = Date()) {
        self.toolState = toolState
        self.detail = detail
        self.packetCount = packetCount
        self.reportCount = reportCount
        self.protocolVersion = protocolVersion
        self.lastStartupMs = lastStartupMs
        self.updatedAt = updatedAt
    }

    /// Whether two statuses say the same thing.
    ///
    /// The daemon refreshes the timestamp of its status file every two
    /// seconds; a status that differs in nothing but `updatedAt` is the same
    /// status for everything the app shows or writes to its log.
    public func hasSameContent(as other: HCIDaemonStatus) -> Bool {
        toolState == other.toolState
            && detail == other.detail
            && packetCount == other.packetCount
            && reportCount == other.reportCount
            && protocolVersion == other.protocolVersion
            && lastStartupMs == other.lastStartupMs
    }

    /// A short line for the panel.
    public var summary: String {
        switch toolState {
        case .starting:
            return L("抓包工具启动中")
        case .running:
            return L("抓包运行中（%lld 包 / %lld 报告）", packetCount, reportCount)
        case .exited:
            return detail.isEmpty ? L("抓包工具已退出") : L("抓包工具已退出：%@", detail)
        case .missing:
            return L("未找到抓包工具")
        case .standby:
            return L("按需待命：说话或打开 HCI 面板时才抓包")
        }
    }

    /// True when the daemon could not start its capture tool.
    public var isBroken: Bool {
        toolState == .exited || toolState == .missing
    }

    /// The protocol this build speaks.
    public static let currentProtocolVersion = 1

    /// Where the daemon writes the status.
    public static let defaultStatusPath = "/var/run/mac-sir/status.json"

    /// Reads the status file, when there is one.
    public static func load(path: String = defaultStatusPath) -> HCIDaemonStatus? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(HCIDaemonStatus.self, from: data)
    }
}
