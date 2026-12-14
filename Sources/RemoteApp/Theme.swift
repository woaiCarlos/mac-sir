import RemoteCore
import SwiftUI

/// The design system of the interface: colours, type scale, spacing, radii
/// and shadows.
///
/// The values are the ones of `design-spec.md`, which took them from the
/// Application design system.  Text never uses the raw success, warning or
/// danger colour - only their ink - and a state is always a dot plus a word,
/// never a colour alone.
enum Theme {

    // MARK: - Colours

    /// The only accent of the interface.
    static let primary = Color(hex: 0x9333EA)
    static let secondary = Color(hex: 0xA855F7)
    static let success = Color(hex: 0x10B981)
    static let warning = Color(hex: 0xF59E0B)
    static let danger = Color(hex: 0xEF4444)

    static let surface = Color(hex: 0xFFFFFF)
    static let surface2 = Color(hex: 0xFCFAFF)
    static let surface3 = Color(hex: 0xFAF7FF)
    static let bg = Color(hex: 0xFDFCFF)

    static let fg = Color(hex: 0x09090B)
    static let fg2 = Color(hex: 0x474749)
    static let muted = Color(hex: 0x6B6B6C)

    static let border = Color(hex: 0xE7E4ED)
    static let borderStrong = Color(hex: 0x94909D)
    static let hover = Color(hex: 0xF5F5F5)
    static let active = Color(hex: 0xEEEEEE)

    static let accent = Color(hex: 0x9333EA)
    static let accentSoft = Color(hex: 0xF1E9FF)
    static let accentSoft2 = Color(hex: 0xE8DAFE)
    static let accentHover = Color(hex: 0x8113D5)
    static let accentPress = Color(hex: 0x7000C0)
    static let accentInk = Color(hex: 0x7000C0)
    static let onAccent = Color.white

    static let successSoft = Color(hex: 0xE9F7EF)
    static let successInk = Color(hex: 0x007245)
    static let successDot = Color(hex: 0x009964)

    static let warningSoft = Color(hex: 0xFFF4E8)
    static let warningInk = Color(hex: 0x9F5200)
    static let warningDot = Color(hex: 0xBF6C00)

    static let dangerSoft = Color(hex: 0xFFEBE8)
    static let dangerInk = Color(hex: 0xAA000F)
    static let dangerDot = Color(hex: 0xEF4444)

    static let idleDot = Color(hex: 0x94909D)

    /// The colour the three shadows are drawn with.
    static let shadowInk = Color(hex: 0x09090B)

    // MARK: - Type

    /// The size ladder of the design system: 12 / 14 / 16 / 20 / 24 / 32.
    enum Size {
        static let s12: CGFloat = 12
        static let s14: CGFloat = 14
        static let s16: CGFloat = 16
        static let s20: CGFloat = 20
        static let s24: CGFloat = 24
        static let s32: CGFloat = 32
    }

    /// The interface font at a size of the ladder.
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    /// Code, readings and HID usages.
    static func mono(_ size: CGFloat = Size.s12) -> Font {
        .system(size: size, design: .monospaced)
    }

    // MARK: - Metrics

    /// The spacing ladder: 4 / 8 / 12 / 16 / 24 / 32.
    enum Space {
        static let s4: CGFloat = 4
        static let s8: CGFloat = 8
        static let s12: CGFloat = 12
        static let s16: CGFloat = 16
        static let s24: CGFloat = 24
        static let s32: CGFloat = 32
    }

    /// Controls 8, cards 12, panels and windows 16.
    enum Radius {
        static let control: CGFloat = 8
        static let card: CGFloat = 12
        static let panel: CGFloat = 16
    }

    /// The smallest height anything clickable may have.
    static let hitHeight: CGFloat = 44

    // MARK: - Shadows

    /// The shadow of a card.
    static func shadowSmall() -> some View {
        Color.clear
            .shadow(color: shadowInk.opacity(0.06), radius: 2, x: 0, y: 1)
            .shadow(color: shadowInk.opacity(0.04), radius: 1, x: 0, y: 1)
    }
}

extension Color {

    /// A colour from a 0xRRGGBB value.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

// MARK: - The state a chip, a health cell or a banner can be in

/// The tone of a status element.
enum ThemeTone: Sendable, Equatable {
    case idle
    case ok
    case warn
    case bad
    case accent

    /// The dot that carries the state; the word beside it carries the meaning.
    var dot: Color {
        switch self {
        case .idle: return Theme.idleDot
        case .ok: return Theme.successDot
        case .warn: return Theme.warningDot
        case .bad: return Theme.dangerDot
        case .accent: return Theme.accent
        }
    }

    /// The ink the text is drawn with: the raw colour is too light on white.
    var ink: Color {
        switch self {
        case .idle: return Theme.fg2
        case .ok: return Theme.successInk
        case .warn: return Theme.warningInk
        case .bad: return Theme.dangerInk
        case .accent: return Theme.accentInk
        }
    }

    /// The pale background behind the text.
    var soft: Color {
        switch self {
        case .idle: return Theme.surface2
        case .ok: return Theme.successSoft
        case .warn: return Theme.warningSoft
        case .bad: return Theme.dangerSoft
        case .accent: return Theme.accentSoft
        }
    }
}

// MARK: - Components

/// A dot that carries a state.
struct ThemeDot: View {

    let tone: ThemeTone

    var body: some View {
        Circle()
            .fill(tone.dot)
            .frame(width: 8, height: 8)
    }
}

/// A status chip: a dot and a word on a pale background.
struct ThemeChip: View {

    let tone: ThemeTone
    let text: String

    var body: some View {
        HStack(spacing: Theme.Space.s8) {
            ThemeDot(tone: tone)
            Text(text)
                .font(Theme.ui(Theme.Size.s12, .semibold))
                .foregroundStyle(tone.ink)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 28)
        .background(Capsule().fill(tone.soft))
    }
}

/// One cell of the health matrix: the state and the name of what it belongs to.
struct ThemeHealthCell: View {

    let tone: ThemeTone
    let state: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                ThemeDot(tone: tone)
                Text(state)
                    .font(Theme.ui(Theme.Size.s12, .semibold))
                    .foregroundStyle(tone.ink)
                    .lineLimit(1)
            }
            Text(label)
                .font(Theme.ui(Theme.Size.s12))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, Theme.Space.s8)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .fill(tone.soft)
        )
    }
}

/// A small tile with a label and a number.
struct ThemeMetric: View {

    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(Theme.ui(Theme.Size.s12))
                .foregroundStyle(Theme.muted)
            Text(value)
                .font(Theme.ui(Theme.Size.s20, .semibold))
                .foregroundStyle(Theme.fg)
                .monospacedDigit()
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Space.s8)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .fill(Theme.surface2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        )
    }
}

/// A message with a tone: an icon, a title, a sentence and at most one button.
struct ThemeBanner<Actions: View>: View {

    let tone: ThemeTone
    let icon: String
    let title: String
    let message: String
    /// A command or a path, in the monospaced face and selectable.
    let note: String?
    @ViewBuilder let actions: () -> Actions

    init(tone: ThemeTone,
         icon: String,
         title: String,
         message: String,
         note: String? = nil,
         @ViewBuilder actions: @escaping () -> Actions = { EmptyView() }) {
        self.tone = tone
        self.icon = icon
        self.title = title
        self.message = message
        self.note = note
        self.actions = actions
    }

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.s12) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(tone.ink)
                .frame(width: 18, height: 18)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.ui(Theme.Size.s14, .semibold))
                    .foregroundStyle(tone.ink)
                Text(message)
                    .font(Theme.ui(Theme.Size.s12))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
                if let note {
                    Text(note)
                        .font(Theme.mono())
                        .foregroundStyle(Theme.fg2)
                        .textSelection(.enabled)
                        .padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
            actions()
        }
        .padding(Theme.Space.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .fill(tone.soft)
        )
    }
}

// MARK: - Card

extension View {

    /// The card of the design system: a white surface, a hairline and a small
    /// shadow.
    func themeCard(padding: CGFloat = Theme.Space.s16,
                   corner: CGFloat = Theme.Radius.card) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(Theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .stroke(Theme.border, lineWidth: 1)
            )
            .shadow(color: Theme.shadowInk.opacity(0.06), radius: 2, x: 0, y: 1)
    }
}
// MARK: - Buttons

/// The label of a themed button: the state colours of the design system.
///
/// A hover changes the background only, a press goes one step deeper, and a
/// disabled button is the one state that is allowed to lose contrast.
private struct ThemeButtonLabel: View {

    enum Kind {
        case primary
        case secondary
        case ghost
    }

    let configuration: ButtonStyleConfiguration
    let kind: Kind

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    /// A disabled button does not answer the pointer.
    private var hovering: Bool { isHovering && isEnabled }

    private var fill: Color {
        switch kind {
        case .primary:
            if configuration.isPressed { return Theme.accentPress }
            return hovering ? Theme.accentHover : Theme.accent
        case .secondary:
            if configuration.isPressed { return Theme.active }
            return hovering ? Theme.hover : Theme.surface
        case .ghost:
            if configuration.isPressed { return Theme.active }
            return hovering ? Theme.hover : Color.clear
        }
    }

    private var ink: Color {
        switch kind {
        case .primary: return Theme.onAccent
        case .secondary: return Theme.fg
        case .ghost: return hovering ? Theme.fg : Theme.fg2
        }
    }

    var body: some View {
        configuration.label
            .font(Theme.ui(Theme.Size.s14, .semibold))
            .foregroundStyle(ink)
            .padding(.horizontal, kind == .ghost ? Theme.Space.s12 : Theme.Space.s16)
            .frame(minHeight: Theme.hitHeight)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    .fill(fill)
            )
            .overlay {
                if kind == .secondary {
                    RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                        .stroke(Theme.borderStrong, lineWidth: 1)
                }
            }
            .modifier(ThemeButtonShadow(isOn: kind == .primary))
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { isHovering = $0 }
            .animation(.easeOut(duration: 0.16), value: hovering)
    }
}

/// The small shadow under the solid button.
private struct ThemeButtonShadow: ViewModifier {

    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn {
            content
                .shadow(color: Theme.shadowInk.opacity(0.06), radius: 2, x: 0, y: 1)
                .shadow(color: Theme.shadowInk.opacity(0.04), radius: 1, x: 0, y: 1)
        } else {
            content
        }
    }
}

/// The one solid button of a viewport.
struct ThemePrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ThemeButtonLabel(configuration: configuration, kind: .primary)
    }
}

/// A button with an outline.
struct ThemeSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ThemeButtonLabel(configuration: configuration, kind: .secondary)
    }
}

/// A button that is only text.
struct ThemeGhostButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ThemeButtonLabel(configuration: configuration, kind: .ghost)
    }
}

// MARK: - Hover

extension View {

    /// The hover of a clickable surface: the background and the border change,
    /// the text never does.
    func themeHover(corner: CGFloat = Theme.Radius.control,
                    fill: Color = Color.clear,
                    border: Color = Color.clear,
                    hoverFill: Color = Theme.hover,
                    hoverBorder: Color = Color.clear) -> some View {
        modifier(ThemeHoverModifier(corner: corner,
                                    fill: fill,
                                    border: border,
                                    hoverFill: hoverFill,
                                    hoverBorder: hoverBorder))
    }

    /// The card of a clickable surface: a white card that answers the pointer.
    func themeLinkCard(padding: CGFloat = Theme.Space.s16,
                       corner: CGFloat = Theme.Radius.card) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .themeHover(corner: corner,
                        fill: Theme.surface,
                        border: Theme.border,
                        hoverFill: Theme.hover,
                        hoverBorder: Theme.borderStrong)
            .shadow(color: Theme.shadowInk.opacity(0.06), radius: 2, x: 0, y: 1)
    }
}

private struct ThemeHoverModifier: ViewModifier {

    let corner: CGFloat
    let fill: Color
    let border: Color
    let hoverFill: Color
    let hoverBorder: Color

    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(isHovering ? hoverFill : fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .stroke(isHovering ? hoverBorder : border, lineWidth: 1)
            )
            .onHover { isHovering = $0 }
    }
}

/// The summary of a folded section: 44pt tall, with the hover of the design
/// system.
struct ThemeDisclosureLabel: View {

    let title: String

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: Theme.Space.s8) {
            Text(title)
                .font(Theme.ui(Theme.Size.s14, .semibold))
                .foregroundStyle(Theme.fg)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Space.s16)
        .frame(maxWidth: .infinity, minHeight: Theme.hitHeight, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .fill(isHovering ? Theme.hover : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }
}

/// The three buttons in their normal and their disabled state, for the
/// offscreen renderer.
struct ThemeButtonStatesPreview: View {

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s12) {
            HStack(spacing: Theme.Space.s8) {
                Button(L("主按钮")) {}.buttonStyle(ThemePrimaryButtonStyle())
                Button(L("次按钮")) {}.buttonStyle(ThemeSecondaryButtonStyle())
                Button(L("文字按钮")) {}.buttonStyle(ThemeGhostButtonStyle())
            }
            HStack(spacing: Theme.Space.s8) {
                Button(L("主按钮")) {}.buttonStyle(ThemePrimaryButtonStyle()).disabled(true)
                Button(L("次按钮")) {}.buttonStyle(ThemeSecondaryButtonStyle()).disabled(true)
                Button(L("文字按钮")) {}.buttonStyle(ThemeGhostButtonStyle()).disabled(true)
            }
        }
        .padding(Theme.Space.s16)
        .background(Theme.surface)
    }
}

// MARK: - The capture daemon

extension RemoteStatus {

    /// The tone of the capture daemon, for a chip or a health cell.
    var captureTone: ThemeTone {
        guard captureDaemonConnected else { return .bad }
        guard let capture = captureStatus else { return .ok }
        if capture.isBroken { return .bad }
        switch capture.toolState {
        case .running: return .ok
        case .starting: return .warn
        case .standby: return .idle
        case .exited, .missing: return .bad
        }
    }

    /// The word beside the dot.
    var captureState: String {
        guard captureDaemonConnected else { return L("未运行") }
        guard let capture = captureStatus else { return L("已连接") }
        switch capture.toolState {
        case .running: return L("运行中")
        case .starting: return L("启动中")
        case .standby: return L("按需待命")
        case .exited: return L("已退出")
        // The tool is missing, not the daemon: "未安装" read as if the
        // daemon itself were not installed.
        case .missing: return L("找不到抓包工具")
        }
    }

    /// Whether the daemon that answers is too old for the on-demand capture.
    ///
    /// A daemon that predates the on-demand capture does not write the
    /// protocol version into its status file, so the app reads it as old and
    /// tells the user to install the daemon again.
    var captureDaemonIsOld: Bool {
        // No status at all is not "old": the daemon may only just have
        // started and not written its status file yet.
        guard captureDaemonConnected, let capture = captureStatus else { return false }
        return capture.protocolVersion == nil
    }
}

// MARK: - A window with a title, a body and a button bar

/// The shell the wizards use: a title, a body and a button bar at the
/// bottom, separated by a hairline.
struct ThemeSheet<Content: View, Footer: View>: View {

    let title: String
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(Theme.ui(Theme.Size.s16, .semibold))
                .foregroundStyle(Theme.fg)
                .tracking(-0.2)
                .padding(.horizontal, Theme.Space.s16)
                .padding(.top, Theme.Space.s16)
                .padding(.bottom, Theme.Space.s12)
            content()
                .padding(.horizontal, Theme.Space.s16)
                .padding(.bottom, Theme.Space.s16)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Theme.Space.s8) { footer() }
                .padding(.horizontal, Theme.Space.s16)
                .padding(.vertical, Theme.Space.s12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface2)
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Theme.border)
                        .frame(height: 1)
                }
        }
        .background(Theme.surface)
    }
}

/// One step of a guide: a number, a title and a sentence.
struct ThemeStep: View {

    let number: Int
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.s12) {
            Text("\(number)")
                .font(Theme.ui(Theme.Size.s12, .bold))
                .foregroundStyle(Theme.accentInk)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Theme.accentSoft))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.ui(Theme.Size.s14, .semibold))
                    .foregroundStyle(Theme.fg)
                Text(detail)
                    .font(Theme.ui(Theme.Size.s12))
                    .foregroundStyle(Theme.fg2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Theme.Space.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        )
    }
}

// MARK: - Switch rows

/// A switch row: the title and its sentence on the left, the switch and its
/// state on the right.
struct ThemeSwitchRow: View {

    let title: String
    var note: String?
    var state: String?
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: Theme.Space.s12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.ui(Theme.Size.s14, .medium))
                    .foregroundStyle(Theme.fg)
                if let note {
                    Text(note)
                        .font(Theme.ui(Theme.Size.s12))
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Theme.Space.s8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Theme.accent)
                .frame(minHeight: Theme.hitHeight)
            Text(state ?? (isOn ? L("开") : L("关")))
                .font(Theme.ui(Theme.Size.s12))
                .foregroundStyle(Theme.muted)
        }
        .frame(minHeight: Theme.hitHeight)
    }
}

/// A switch with its label in front of it, for the rows that hold two of them.
struct ThemeInlineSwitch: View {

    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: Theme.Space.s8) {
            Text(title)
                .font(Theme.ui(Theme.Size.s14, .medium))
                .foregroundStyle(Theme.fg)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Theme.accent)
                .frame(minHeight: Theme.hitHeight)
        }
    }
}
