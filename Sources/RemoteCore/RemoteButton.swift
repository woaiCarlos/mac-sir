import Foundation

/// Logical remote buttons, independent of any particular remote's HID encoding.
///
/// The set covers every control the Apple TV Siri Remote (A1962) exposes as a
/// discrete HID button. Touch / voice are separate event kinds and are
/// not modelled here.
public enum RemoteButton: String, Sendable, CaseIterable, Codable {
    case up
    case down
    case left
    case right

    /// Touchpad / clickpad centre press
    case select
    /// TV / Home button
    case home
    /// "Back" / dismiss style button
    case back
    /// Home / Menu button
    case menu
    /// Siri / voice assistant button
    case siri
    /// Playback transport
    case playPause
    case rewind
    case fastForward

    /// Audio
    case volumeUp
    case volumeDown
    case mute

    /// Power
    case tvPower

    /// Any button whose usage we do not (yet) recognise.
    case unknown
}

extension RemoteButton {
    /// Human readable label used by the UI layer.
    public var title: String {
        switch self {
        case .up: return L("向上")
        case .down: return L("向下")
        case .left: return L("向左")
        case .right: return L("向右")
        case .select: return L("确认")
        case .home: return L("TV / 控制中心")
        case .back: return L("返回")
        case .menu: return "Menu"
        case .siri: return L("Siri / 麦克风")
        case .playPause: return L("播放 / 暂停")
        case .rewind: return L("上一首")
        case .fastForward: return L("下一首")
        case .volumeUp: return L("音量加")
        case .volumeDown: return L("音量减")
        case .mute: return L("静音")
        case .tvPower: return L("电源")
        case .unknown: return L("未知")
        }
    }

    /// The inputs the A1962 has, in the order the mapping page lists them:
    /// the centre of the touch surface, the four round buttons below it and
    /// the two ends of the volume rocker.
    ///
    /// This remote has no direction keys - its touch surface is a plain glass
    /// pad, not a clickpad ring - so `up` / `down` / `left` / `right` are
    /// not listed.  The cases stay in the enum because newer remotes and
    /// older configuration files use them.
    public static let a1962Inputs: [RemoteButton] = [
        .select, .menu, .home, .siri, .playPause, .volumeUp, .volumeDown
    ]
}
