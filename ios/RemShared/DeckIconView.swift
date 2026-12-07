import SwiftUI

/// Renders a deck's optional single-grapheme emoji icon centered in a consistent icon slot,
/// falling back to a quiet neutral SF Symbol (`folder` for parent decks, `rectangle.stack`
/// for leaf decks) when no emoji is set.
///
/// Shared across `RemApp`, `RemWidgets`, and `RemShareExtension`.
public struct DeckIconView: View {
    public let icon: String?
    public var hasSubdecks: Bool = false
    public let size: CGFloat
    public let slotWidth: CGFloat?
    public var fallbackColor: Color = RemSharedColor.muted
    public var symbolWeight: Font.Weight = .medium

    @ScaledMetric private var scaledSize: CGFloat
    @ScaledMetric private var scaledSlotWidth: CGFloat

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
        self._scaledSize = ScaledMetric(wrappedValue: size, relativeTo: .body)
        self._scaledSlotWidth = ScaledMetric(wrappedValue: slotWidth ?? 0, relativeTo: .body)
    }

    public static func normalizedIcon(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    public static func hasCustomIcon(_ raw: String?) -> Bool {
        normalizedIcon(raw) != nil
    }

    private var normalizedIcon: String? {
        Self.normalizedIcon(icon)
    }

    public var body: some View {
        Group {
            if let emoji = normalizedIcon {
                Text(emoji)
                    .font(.system(size: scaledSize))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else {
                Image(systemName: hasSubdecks ? "folder" : "rectangle.stack")
                    .font(.system(size: max(11, scaledSize * 0.82), weight: symbolWeight))
                    .foregroundStyle(fallbackColor)
            }
        }
        .frame(width: slotWidth != nil ? scaledSlotWidth : nil, alignment: .center)
        .accessibilityHidden(true)
    }
}
