import Foundation
import CoreGraphics

/// The text the settings window shows for an action.
///
/// The key names come from the ANSI virtual key codes of macOS: a virtual
/// key code is a position on the keyboard, so the label is the ANSI one even
/// when another layout is active.
public enum ShortcutFormatter {

    /// The title of an action.
    public static func title(for action: RemoteAction) -> String {
        switch action {
        case .none:
            return L("禁用")
        case let .key(code, modifier):
            return shortcutTitle(code: code, modifiers: modifier.map { [$0] } ?? [])
        case let .shortcut(code, modifiers):
            return shortcutTitle(code: code, modifiers: modifiers)
        case let .modifierKeys(keyCodes):
            let modifiers = keyCodes.compactMap { KeyboardModifierCapture.modifier(forKeyCode: $0) }
            let ordered = ModifierKey.displayOrder.filter { modifiers.contains($0) }
            guard !ordered.isEmpty else { return L("修饰键") }
            return ordered.map(\.symbol).joined(separator: "+")
        case let .media(key):
            return key.title
        case let .text(text):
            return L("文本「%@」", text)
        case let .paste(text):
            return L("粘贴「%@」", text)
        case let .mouse(button):
            return button.title
        case let .system(action):
            return action.title
        case let .launchApp(_, name):
            return L("启动「%@」", name)
        case let .script(source):
            return L("脚本（%lld 行）", Self.lineCount(of: source))
        case .dictation:
            return L("系统听写")
        case .typeless:
            return L("Typeless（短按 1/2/3 下选模式，长按说话，松开提交）")
        }
    }

    /// How many lines a script has.
    ///
    /// The lines are counted without splitting the script: a line break is
    /// one character of the text, and an empty script still has one line.
    /// A carriage return and a line feed together are one character in
    /// Swift and are therefore not a line break here - the same answer the
    /// split gave.
    public static func lineCount(of script: String) -> Int {
        var lines = 1
        for character in script where character == "\n" {
            lines += 1
        }
        return lines
    }

    /// The title of a shortcut: the modifier symbols in the macOS order,
    /// then the name of the key.
    public static func shortcutTitle(code: CGKeyCode, modifiers: [ModifierKey]) -> String {
        let symbols = ModifierKey.displayOrder
            .filter { modifiers.contains($0) }
            .map(\.symbol)
        let key = keyName(for: code) ?? L("键 %lld", Int(code))
        guard !symbols.isEmpty else { return key }
        return symbols.joined(separator: "+") + "+" + key
    }

    /// The name of a virtual key code, or nil when it is not in the table.
    public static func keyName(for code: CGKeyCode) -> String? {
        names[code]
    }

    /// ANSI virtual key codes (Carbon HIToolbox Events.h).
    private static let names: [CGKeyCode: String] = [
        0x00: "A", 0x01: "S", 0x02: "D", 0x03: "F", 0x04: "H", 0x05: "G",
        0x06: "Z", 0x07: "X", 0x08: "C", 0x09: "V", 0x0B: "B", 0x0C: "Q",
        0x0D: "W", 0x0E: "E", 0x0F: "R", 0x10: "Y", 0x11: "T", 0x1F: "O",
        0x20: "U", 0x22: "I", 0x23: "P", 0x25: "L", 0x26: "J", 0x28: "K",
        0x2D: "N", 0x2E: "M",
        0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x16: "6", 0x17: "5",
        0x19: "9", 0x1A: "7", 0x1C: "8", 0x1D: "0",
        0x18: "=", 0x1B: "-", 0x1E: "]", 0x21: "[", 0x27: "'", 0x29: ";",
        0x2A: "\\", 0x2B: ",", 0x2C: "/", 0x2F: ".", 0x32: "\u{60}",
        0x24: L("回车"), 0x30: "Tab", 0x31: L("空格"), 0x33: L("退格"), 0x35: "Esc",
        0x75: L("前删"), 0x73: "Home", 0x77: "End", 0x74: "PageUp", 0x79: "PageDown",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6",
        0x62: "F7", 0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
    ]
}
