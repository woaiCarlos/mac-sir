import Foundation
import CoreGraphics

/// A concrete action the app can perform on the Mac.
public enum RemoteAction: Sendable, Equatable, Codable, Hashable {

    /// A shortcut whose modifiers are in the display order, so two spellings
    /// of the same combination compare equal.
    public static func shortcutAction(code: CGKeyCode,
                                      modifiers: [ModifierKey]) -> RemoteAction {
        .shortcut(code: code,
                  modifiers: ModifierKey.displayOrder.filter { modifiers.contains($0) })
    }
    case none
    /// A keyboard key with optional modifiers.
    case key(code: CGKeyCode, modifier: ModifierKey?)
    /// A keyboard shortcut with any number of modifiers.
    ///
    /// The single modifier case above is the shape the first version of the
    /// mapping store wrote; it stays so stored mappings keep decoding.
    case shortcut(code: CGKeyCode, modifiers: [ModifierKey])
    /// Modifier keys only, in the order they were pressed.
    ///
    /// The reference records such a shortcut when every modifier was released
    /// without a key having been pressed in between.  The key codes are the
    /// ones that were pressed, plus the canonical left key of a modifier that
    /// was already held when the recording started; the injector plans one
    /// event per key in the order of the modifier flags and adds the side
    /// flags of the keys it finds here.
    case modifierKeys([CGKeyCode])
    /// A media / audio key.
    case media(MediaKey)
    /// A mouse button.
    case mouse(MouseButton)
    /// An action of the system itself.
    case system(SystemAction)
    /// Starts an application.
    case launchApp(bundleID: String, name: String)
    /// An AppleScript that is run when the button is pressed.
    case script(String)
    /// Starts macOS Dictation by replaying the recorded shortcut.
    case dictation
    /// Literal text typed into the focused field.
    case text(String)
    /// Text that is put on the clipboard and pasted with Command-V.
    case paste(String)
    /// Drives the Typeless application through its own shortcuts.
    ///
    /// One, two or three short presses of the button select the mode and
    /// press its shortcut; holding the button is the user speaking, and
    /// releasing that hold presses the main shortcut, which is what Typeless
    /// expects to finish a session.  See `TypelessShortcutController`.
    case typeless
}

/// The mouse buttons an action can press.
public enum MouseButton: String, Sendable, Equatable, Codable, Hashable, CaseIterable {
    case left
    case right
    case middle

    public var title: String {
        switch self {
        case .left: return L("鼠标左键")
        case .right: return L("鼠标右键")
        case .middle: return L("鼠标中键")
        }
    }
}

/// How a text reaches the focused app.
public enum TextActionMode: String, Sendable, Equatable, CaseIterable {
    /// The text is typed character by character.
    case type
    /// The text goes on the clipboard and is pasted with Command-V.
    case paste

    public var title: String {
        switch self {
        case .type: return L("直接打出")
        case .paste: return L("放进剪贴板后粘贴（⌘V）")
        }
    }
}

/// The text action the settings window builds from what the user typed.
public enum TextAction {

    /// The action for a text, or nil when there is nothing to type.
    public static func action(for text: String, mode: TextActionMode = .type) -> RemoteAction? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch mode {
        case .type: return .text(trimmed)
        case .paste: return .paste(trimmed)
        }
    }
}

public enum ModifierKey: Sendable, Equatable, Codable, Hashable {
    case command
    case control
    case option
    case shift

    /// The Fn key.
    ///
    /// macOS sets this flag implicitly on 25 key codes (the function keys,
    /// Home / End / PageUp / PageDown, ForwardDelete and the arrow keys), so a
    /// recording drops it for those keys - see `KeyboardModifierCapture`.
    case function

    /// The symbol macOS uses for the modifier in a shortcut.
    public var symbol: String {
        switch self {
        case .command: return "⌘"
        case .control: return "⌃"
        case .option: return "⌥"
        case .shift: return "⇧"
        case .function: return "fn"
        }
    }

    /// The order macOS shows the modifiers in: control, option, shift, command,
    /// then fn.
    public static let displayOrder: [ModifierKey] = [.control, .option, .shift, .command, .function]

    /// The event flag of one modifier.
    public var eventFlags: CGEventFlags {
        switch self {
        case .command: return .maskCommand
        case .control: return .maskControl
        case .option: return .maskAlternate
        case .shift: return .maskShift
        case .function: return .maskSecondaryFn
        }
    }

    /// The flags of a set of modifiers.
    public static func eventFlags(for modifiers: [ModifierKey]) -> CGEventFlags {
        var flags: CGEventFlags = []
        for modifier in modifiers {
            flags.insert(modifier.eventFlags)
        }
        return flags
    }
}

/// Media keys are not regular key codes on macOS - they are delivered as
/// system defined events with an NX_KEYTYPE payload.
public enum MediaKey: Sendable, Equatable, Codable, Hashable {
    case volumeUp
    case volumeDown
    case mute
    case playPause
    case next
    case previous

    /// The name the settings window shows.
    public var title: String {
        switch self {
        case .volumeUp: return L("音量 +")
        case .volumeDown: return L("音量 −")
        case .mute: return L("静音")
        case .playPause: return L("播放 / 暂停")
        case .next: return L("下一首")
        case .previous: return L("上一首")
        }
    }

    /// NX_KEYTYPE values from IOKit/hidsystem/ev_keymap.h
    public var nxKeyType: Int {
        switch self {
        case .volumeUp: return 0
        case .volumeDown: return 1
        case .mute: return 7
        case .playPause: return 16
        case .next: return 17
        case .previous: return 18
        }
    }
}

/// Default mapping from logical buttons to actions.
///
/// These are the defaults only; the settings layer is expected to let the
/// user override every entry.
public enum DefaultActionMap {
    public static func action(for button: RemoteButton) -> RemoteAction {
        switch button {
        case .up: return .key(code: 126, modifier: nil)          // arrow up
        case .down: return .key(code: 125, modifier: nil)        // arrow down
        case .left: return .key(code: 123, modifier: nil)        // arrow left
        case .right: return .key(code: 124, modifier: nil)       // arrow right
        case .select: return .key(code: 36, modifier: nil)       // return
        case .home: return .none
        case .back: return .key(code: 53, modifier: nil)         // escape
        case .menu: return .none
        case .siri: return .none
        case .playPause: return .media(.playPause)
        case .rewind: return .media(.previous)
        case .fastForward: return .media(.next)
        case .volumeUp: return .media(.volumeUp)
        case .volumeDown: return .media(.volumeDown)
        case .mute: return .media(.mute)
        case .tvPower: return .none
        case .unknown: return .none
        }
    }
}

/// The actions the settings window offers for every button.
///
/// The catalogue is intentionally short: the reference implementation allows a
/// free key recorder, which needs a global event tap and is not part of
/// this implementation yet.
public enum ActionCatalog {

    public struct Preset: Identifiable {
        /// The position in the list the preset belongs to.
        ///
        /// SwiftUI asks every option of every picker for its id on every
        /// layout pass, so reading it has to be free.  It used to be built
        /// from `String(describing:)`, which reflects over the action and
        /// demangles its type name - the mapping page has twenty one action
        /// pickers, so that was hundreds of reflections per pass and the
        /// window could not keep up with the display.
        public let id: Int
        public let title: String
        public let action: RemoteAction

        public init(id: Int, title: String, action: RemoteAction) {
            self.id = id
            self.title = title
            self.action = action
        }

        /// The form the catalogue below is written in; `presets` and
        /// `options(including:)` assign the position.
        init(title: String, action: RemoteAction) {
            self.init(id: 0, title: title, action: action)
        }
    }

    /// The presets plus the given action when it is not one of them.
    ///
    /// A recorded shortcut is not in the catalogue, and a picker whose
    /// selection is not among its tags shows nothing, so the current value
    /// is always offered as well.
    public static func options(including action: RemoteAction) -> [Preset] {
        if presets.contains(where: { $0.action == action }) { return presets }
        return cache.options(including: action)
    }

    /// The lists of options that were built already.
    ///
    /// The mapping page asks every picker for its options on every layout
    /// pass, and a recorded shortcut is not a preset: the list of the
    /// presets plus the one entry was built again and again.  The cache
    /// holds the list of every action that was asked for, and the lock keeps
    /// it safe for the layout on the main thread and for the command line
    /// and the self check on the other threads.
    private final class OptionsCache: @unchecked Sendable {

        /// How many lists the cache holds at most.
        ///
        /// The mappings of the user decide how many actions there are; the
        /// limit keeps a long life from collecting them all.
        private static let limit = 64

        private let lock = NSLock()
        private var lists: [RemoteAction: [Preset]] = [:]

        func options(including action: RemoteAction) -> [Preset] {
            lock.lock()
            defer { lock.unlock() }
            if let hit = lists[action] { return hit }
            let list = ActionCatalog.presets
                + [Preset(id: ActionCatalog.presets.count,
                          title: ShortcutFormatter.title(for: action),
                          action: action)]
            if lists.count >= Self.limit {
                // The cache is full.  Which list is dropped does not matter:
                // the list of an action is the same every time it is built.
                if let someKey = lists.keys.first { lists.removeValue(forKey: someKey) }
            }
            lists[action] = list
            return list
        }
    }

    private static let cache = OptionsCache()

    public static let presets: [Preset] = [
        Preset(title: L("禁用"), action: .none),
        Preset(title: L("↑ 上"), action: .key(code: 126, modifier: nil)),
        Preset(title: L("↓ 下"), action: .key(code: 125, modifier: nil)),
        Preset(title: L("← 左"), action: .key(code: 123, modifier: nil)),
        Preset(title: L("→ 右"), action: .key(code: 124, modifier: nil)),
        Preset(title: L("回车"), action: .key(code: 36, modifier: nil)),
        Preset(title: "Esc", action: .key(code: 53, modifier: nil)),
        Preset(title: L("空格"), action: .key(code: 49, modifier: nil)),
        Preset(title: "Tab", action: .key(code: 48, modifier: nil)),
        Preset(title: L("退格"), action: .key(code: 51, modifier: nil)),
        // The shortcuts the reference sends itself for two of its trackpad
        // gestures (feature B13): magnify posts ⌘= / ⌘− per 0.15 of pinch,
        // navigate posts ⌘[ / ⌘] when its keyboard switch is on.  The
        // gestures themselves need a private MultitouchSupport event.
        Preset(title: L("放大（⌘+=）"), action: .key(code: 24, modifier: .command)),
        Preset(title: L("缩小（⌘+−）"), action: .key(code: 27, modifier: .command)),
        Preset(title: L("后退（⌘+[）"), action: .key(code: 33, modifier: .command)),
        Preset(title: L("前进（⌘+]）"), action: .key(code: 30, modifier: .command)),
        Preset(title: L("⌘+空格"), action: .key(code: 49, modifier: .command)),
        Preset(title: "⌥+Tab", action: .key(code: 48, modifier: .option)),
        Preset(title: L("⌃+⌘+空格"), action: .shortcutAction(code: 49, modifiers: [.control, .command])),
        Preset(title: L("播放 / 暂停"), action: .media(.playPause)),
        Preset(title: L("上一首"), action: .media(.previous)),
        Preset(title: L("下一首"), action: .media(.next)),
        Preset(title: L("音量 +"), action: .media(.volumeUp)),
        Preset(title: L("音量 −"), action: .media(.volumeDown)),
        Preset(title: L("静音"), action: .media(.mute)),
        Preset(title: L("鼠标左键"), action: .mouse(.left)),
        Preset(title: L("鼠标右键"), action: .mouse(.right)),
        Preset(title: L("鼠标中键"), action: .mouse(.middle)),
        Preset(title: L("锁定屏幕"), action: .system(.lockScreen)),
        Preset(title: L("调度中心"), action: .system(.missionControl)),
        Preset(title: L("应用窗口"), action: .system(.appExpose)),
        Preset(title: L("启动台"), action: .system(.launchpad)),
        Preset(title: L("显示桌面"), action: .system(.showDesktop)),
        Preset(title: L("聚焦搜索"), action: .system(.spotlight)),
        Preset(title: L("屏幕保护程序"), action: .system(.screenSaver)),
        Preset(title: L("Typeless（短按 1/2/3 下选模式，长按说话，松开提交）"), action: .typeless),
    ].enumerated().map { Preset(id: $0.offset, title: $0.element.title, action: $0.element.action) }
}
