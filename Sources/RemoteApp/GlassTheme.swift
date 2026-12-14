import SwiftUI

/// The names the interface used before the redesign.
///
/// The redesign brought its own design system (`Theme`); these names stay so
/// the pages that have not been rewritten yet follow the new palette without
/// being touched, and they are replaced page by page.
enum Glass {

    // MARK: Base

    /// The window background.
    static let base = Theme.bg
    /// A soft glow in the top left corner of the window.
    static let baseGlow = Theme.accentSoft
    /// The rail behind the page icons.
    static let rail = Theme.surface2

    // MARK: Surfaces

    /// A card on the window background.
    static let card = Theme.surface
    /// A card that sits on another card.
    static let cardRaised = Theme.surface2
    /// The hairline around a card.
    static let stroke = Theme.border
    /// The hairline of a control that is selected.
    static let strokeStrong = Theme.borderStrong

    // MARK: Text

    static let text = Theme.fg
    static let textSecondary = Theme.fg2
    static let textTertiary = Theme.muted

    // MARK: Accents

    static let blue = Theme.accent
    static let green = Theme.successDot
    static let orange = Theme.warningDot
    static let red = Theme.dangerDot
    static let purple = Theme.secondary
    static let cyan = Theme.accent

    /// The window background.
    static var background: some View {
        Theme.bg
    }
}

extension View {

    /// Wraps the view in a card of the design system.
    func glassCard(corner: CGFloat = Theme.Radius.card,
                   padding: CGFloat = Theme.Space.s16,
                   raised: Bool = false) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(raised ? Theme.surface2 : Theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .stroke(Theme.border, lineWidth: 1)
            )
            .shadow(color: Theme.shadowInk.opacity(0.06), radius: 2, x: 0, y: 1)
    }

    /// The panel a settings page sits in.
    func glassPage() -> some View {
        self
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .glassCard(corner: Theme.Radius.panel, padding: Theme.Space.s24)
    }
}

/// A section heading of a page: only the type carries it, the accent bar of
/// the old look is gone.
struct GlassSectionHeader: View {

    let title: String

    var body: some View {
        Text(title)
            .font(Theme.ui(Theme.Size.s16, .semibold))
            .foregroundStyle(Theme.fg)
            .tracking(-0.2)
    }
}

/// One entry of the rail on the left of the main window.
struct GlassRailItem: View {

    let icon: String
    let title: String
    let tint: Color
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                Text(title)
                    .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? Theme.accentInk : Theme.fg2)
            // The whole cell is the target.  The button used to be 62 by 50
            // points inside a rail of 86, and its background is transparent
            // when it is not selected - so only the icon and the title
            // reacted, and a click that landed beside them did nothing.
            .frame(maxWidth: .infinity)
            .frame(height: 58)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .fill(isSelected ? Theme.accentSoft : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
    }
}

/// A small status chip, used in the header of the window.
struct GlassChip: View {

    let icon: String
    let text: String
    let tint: Color

    var body: some View {
        HStack(spacing: Theme.Space.s8) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(Theme.ui(Theme.Size.s12, .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .frame(minHeight: 28)
        .background(Capsule().fill(tint.opacity(0.12)))
    }
}