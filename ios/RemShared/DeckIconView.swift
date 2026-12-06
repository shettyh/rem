import SwiftUI

/// Renders a deck's optional single-grapheme emoji icon centered in a consistent icon slot,
/// falling back to a quiet neutral SF Symbol (`folder` for parent decks, `rectangle.stack`
/// for leaf decks) when no emoji is set.
///
/// Shared across `RemApp`, `RemWidgets`, and `RemShareExtension`.
public struct DeckIconView: View {
    public let icon: String?
    public var hasSubdecks: Bool = false
    public var size: CGFloat = 15
    public var slotWidth: CGFloat? = 20
    public var fallbackColor: Color = RemSharedColor.muted
    public var symbolWeight: Font.Weight = .medium

    public init(
        icon: String?,
        hasSubdecks: Bool = false,
        size: CGFloat = 15,
        slotWidth: CGFloat? = 20,
        fallbackColor: Color = RemSharedColor.muted,
        symbolWeight: Font.Weight = .medium
    ) {
        self.icon = icon
        self.hasSubdecks = hasSubdecks
        self.size = size
        self.slotWidth = slotWidth
        self.fallbackColor = fallbackColor
        self.symbolWeight = symbolWeight
    }

    private var normalizedIcon: String? {
        guard let raw = icon?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    public var body: some View {
        Group {
            if let emoji = normalizedIcon {
                Text(emoji)
                    .font(.system(size: size))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else {
                Image(systemName: hasSubdecks ? "folder" : "rectangle.stack")
                    .font(.system(size: max(11, size * 0.82), weight: symbolWeight))
                    .foregroundStyle(fallbackColor)
            }
        }
        .frame(width: slotWidth, alignment: .center)
        .accessibilityHidden(true)
    }
}
