import SwiftUI
import UIKit

/// Native Apple semantic visual tokens paired with rem's brand indigo accent and FSRS grade palette.
enum RemColor {
    static let bg = Color(uiColor: .systemBackground)
    static let bgInset = Color(uiColor: .secondarySystemBackground)
    static let groupedBg = Color(uiColor: .systemGroupedBackground)
    static let chrome = Color(uiColor: .secondarySystemBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let surfaceInset = Color(uiColor: .tertiarySystemGroupedBackground)
    static let border = Color(uiColor: .separator)
    static let borderStrong = Color(uiColor: .opaqueSeparator)
    static let text = Color(uiColor: .label)
    static let muted = Color(uiColor: .secondaryLabel)
    static let faint = Color(uiColor: .tertiaryLabel)

    /// Brand indigo tuned to pass WCAG AA (>= 4.5:1) against white foregrounds AND OLED dark backgrounds.
    static let accent = dynamic(light: 0x5A47E8, dark: 0x6F5DF4)
    static let accentHover = dynamic(light: 0x4A39D6, dark: 0x8273FA)
    static let onAccent = Color.white
    static let accentTint = dynamic(
        light: UIColor(hex: 0x5A47E8, alpha: 0.11),
        dark: UIColor(hex: 0x6F5DF4, alpha: 0.20)
    )
    /// High-contrast accent foreground for inline search highlights over `accentTint` (>= 4.5:1 in both modes).
    static let searchHighlightText = dynamic(light: 0x4A39D6, dark: 0xC4BCFF)

    static let codeBg = dynamic(light: 0x1E1E22, dark: 0x141416)
    static let codeFg = Color(uiColor: UIColor(hex: 0xECEAF6))

    /// Semantic grade roles tuned to pass WCAG AA (>= 4.5:1) on light & dark surfaces, aligned with Desktop `tokens.css`.
    static let again = dynamic(light: 0xC8232C, dark: 0xFF5C61)
    static let againBg = dynamic(
        light: UIColor(hex: 0xC8232C, alpha: 0.11),
        dark: UIColor(hex: 0xFF5C61, alpha: 0.18)
    )
    static let hard = dynamic(light: 0xA35200, dark: 0xF59F3D)
    static let hardBg = dynamic(
        light: UIColor(hex: 0xA35200, alpha: 0.11),
        dark: UIColor(hex: 0xF59F3D, alpha: 0.18)
    )
    static let good = dynamic(light: 0x137A47, dark: 0x34C77B)
    static let goodBg = dynamic(
        light: UIColor(hex: 0x137A47, alpha: 0.11),
        dark: UIColor(hex: 0x34C77B, alpha: 0.18)
    )
    static let easy = accent
    static let easyBg = accentTint
    static let danger = again

    static let deckPalette: [String] = [
        "#5a47e8",
        "#1e9b5e",
        "#d97914",
        "#dc2a2f",
        "#3ba0e8",
        "#6f6965"
    ]

    static func deckColorAccessibilityName(for hex: String) -> String {
        switch hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "#5a47e8", "#5e6ad2": return "Indigo"
        case "#1e9b5e": return "Green"
        case "#d97914", "#d97757": return "Orange"
        case "#dc2a2f": return "Red"
        case "#3ba0e8", "#2f6fed": return "Blue"
        case "#6f6965": return "Warm Gray"
        default: return "Custom color"
        }
    }

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        dynamic(light: UIColor(hex: light), dark: UIColor(hex: dark))
    }

    private static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }
}

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b, alpha: alpha)
    }
}

extension Color {
    init(hexString: String, fallback: Color = RemColor.accent) {
        let cleaned = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else {
            self = fallback
            return
        }
        self = Color(uiColor: UIColor(hex: value))
    }
}

enum CardTextSize: String, CaseIterable, Identifiable {
    case compact
    case `default`
    case large

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .compact: return "S"
        case .default: return "M"
        case .large: return "L"
        }
    }

    var menuLabel: String {
        switch self {
        case .compact: return "Small"
        case .default: return "Medium"
        case .large: return "Large"
        }
    }

    var questionSize: CGFloat {
        switch self {
        case .compact: return 19
        case .default: return 22
        case .large: return 26
        }
    }

    var revealedQuestionSize: CGFloat {
        switch self {
        case .compact: return 15
        case .default: return 17
        case .large: return 19
        }
    }

    var answerSize: CGFloat {
        switch self {
        case .compact: return 15
        case .default: return 17
        case .large: return 19
        }
    }

    var codeSize: CGFloat {
        switch self {
        case .compact: return 12
        case .default: return 13
        case .large: return 14.5
        }
    }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum RemRadius {
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 20
}

enum RemLayout {
    /// Unified Quiet Paper readable column width across Today, Lists, Stats, and Review
    /// on iPad and unfolded iPhone Duo so switching destinations keeps a consistent spine.
    static let contentMeasure: CGFloat = 760
    /// Reading measure for review cards, Today, and capture on 7.6"–13" displays.
    static let readingMeasure: CGFloat = contentMeasure
    /// Comfortable max width for inset-grouped lists and analytics on iPad / unfolded iPhone Duo.
    static let wideContentMeasure: CGFloat = contentMeasure
    /// Default horizontal inset used by UIKit `.insetGrouped` lists/forms.
    static let defaultInsetGroupedMargin: CGFloat = 20

    /// Horizontal content margin needed to center content within `maxContentWidth` while
    /// preserving `minimumPadding` on compact displays (iPhone, folded Duo, narrow Split View).
    static func adaptiveHorizontalMargin(
        for containerWidth: CGFloat,
        maxContentWidth: CGFloat = wideContentMeasure,
        minimumPadding: CGFloat = 0
    ) -> CGFloat {
        guard containerWidth > maxContentWidth else { return minimumPadding }
        return max(minimumPadding, floor((containerWidth - maxContentWidth) / 2.0))
    }
}

struct RemReadableMeasureModifier: ViewModifier {
    let maxWidth: CGFloat

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity)
    }
}

struct RemReadableListMarginsModifier: ViewModifier {
    let maxWidth: CGFloat
    @State private var containerWidth: CGFloat = 0

    /// Extra horizontal safe-area inset added symmetrically on top of UIKit's existing
    /// safe-area insets (such as iPadOS 27's floating Liquid Glass sidebar or unfolded iPhone
    /// Duo's trailing hardware rail) and UIKit's default ~20pt `.insetGrouped` margin so
    /// list/form cards center cleanly to `maxWidth` without clobbering any system safe area.
    private var extraHorizontalSafePadding: CGFloat {
        let desiredMargin = RemLayout.adaptiveHorizontalMargin(
            for: containerWidth,
            maxContentWidth: maxWidth,
            minimumPadding: 0
        )
        let extra = desiredMargin - RemLayout.defaultInsetGroupedMargin
        return extra > 0 ? extra : 0
    }

    func body(content: Content) -> some View {
        // Measure outside `.safeAreaPadding` so `proxy.size.width` reflects the unpadded
        // safe-area width (preventing feedback loops).
        content
            .safeAreaPadding(.horizontal, extraHorizontalSafePadding)
            .onGeometryChange(for: Int.self) { proxy in
                Int(proxy.size.width.rounded())
            } action: { width in
                let next = CGFloat(width)
                if containerWidth != next {
                    containerWidth = next
                }
            }
    }
}

extension View {
    func remReadableMeasure(_ maxWidth: CGFloat = RemLayout.readingMeasure) -> some View {
        modifier(RemReadableMeasureModifier(maxWidth: maxWidth))
    }

    func remReadableListMargins(maxWidth: CGFloat = RemLayout.wideContentMeasure) -> some View {
        modifier(RemReadableListMarginsModifier(maxWidth: maxWidth))
    }
}

enum RemDocs {
    static let selfHostingGuideURL = URL(string: "https://github.com/shettyh/rem/blob/main/sync-server/README.md")!
    static let privacyPolicyURL = URL(string: "https://rem-sync.shettyh.fyi/privacy")!
    static let termsOfUseURL = URL(string: "https://rem-sync.shettyh.fyi/terms")!
    static let supportURL = URL(string: "https://rem-sync.shettyh.fyi/support")!
}

/// Official 4-color Google "G" mark drawn as crisp vector paths for Sign-In buttons.
struct GoogleLogoMark: View {
    var size: CGFloat = 16

    var body: some View {
        Canvas { context, canvasSize in
            let scale = min(canvasSize.width, canvasSize.height) / 24.0
            let transform = CGAffineTransform(scaleX: scale, y: scale)

            // Blue
            var blue = Path()
            blue.move(to: CGPoint(x: 23.49, y: 12.27))
            blue.addCurve(to: CGPoint(x: 23.29, y: 10.0), control1: CGPoint(x: 23.49, y: 11.48), control2: CGPoint(x: 23.42, y: 10.72))
            blue.addLine(to: CGPoint(x: 12.0, y: 10.0))
            blue.addLine(to: CGPoint(x: 12.0, y: 14.3))
            blue.addLine(to: CGPoint(x: 18.45, y: 14.3))
            blue.addCurve(to: CGPoint(x: 16.06, y: 17.92), control1: CGPoint(x: 18.17, y: 15.8), control2: CGPoint(x: 17.32, y: 17.07))
            blue.addLine(to: CGPoint(x: 16.06, y: 20.92))
            blue.addLine(to: CGPoint(x: 19.93, y: 20.92))
            blue.addCurve(to: CGPoint(x: 23.49, y: 12.27), control1: CGPoint(x: 22.19, y: 18.84), control2: CGPoint(x: 23.49, y: 15.77))
            blue.closeSubpath()
            context.fill(blue.applying(transform), with: .color(Color(hexString: "4285F4")))

            // Green
            var green = Path()
            green.move(to: CGPoint(x: 12.0, y: 24.0))
            green.addCurve(to: CGPoint(x: 19.93, y: 21.09), control1: CGPoint(x: 15.24, y: 24.0), control2: CGPoint(x: 17.95, y: 22.93))
            green.addLine(to: CGPoint(x: 16.06, y: 18.09))
            green.addCurve(to: CGPoint(x: 12.0, y: 19.24), control1: CGPoint(x: 14.99, y: 18.81), control2: CGPoint(x: 13.62, y: 19.24))
            green.addCurve(to: CGPoint(x: 5.28, y: 14.29), control1: CGPoint(x: 8.88, y: 19.24), control2: CGPoint(x: 6.23, y: 17.13))
            green.addLine(to: CGPoint(x: 1.28, y: 14.29))
            green.addLine(to: CGPoint(x: 1.28, y: 17.39))
            green.addCurve(to: CGPoint(x: 12.0, y: 24.0), control1: CGPoint(x: 3.25, y: 21.31), control2: CGPoint(x: 7.31, y: 24.0))
            green.closeSubpath()
            context.fill(green.applying(transform), with: .color(Color(hexString: "34A853")))

            // Yellow
            var yellow = Path()
            yellow.move(to: CGPoint(x: 5.28, y: 14.29))
            yellow.addCurve(to: CGPoint(x: 4.9, y: 12.0), control1: CGPoint(x: 5.04, y: 13.57), control2: CGPoint(x: 4.9, y: 12.8))
            yellow.addCurve(to: CGPoint(x: 5.28, y: 9.71), control1: CGPoint(x: 4.9, y: 11.2), control2: CGPoint(x: 5.04, y: 10.43))
            yellow.addLine(to: CGPoint(x: 5.28, y: 6.61))
            yellow.addLine(to: CGPoint(x: 1.28, y: 6.61))
            yellow.addCurve(to: CGPoint(x: 0.0, y: 12.0), control1: CGPoint(x: 0.46, y: 8.23), control2: CGPoint(x: 0.0, y: 10.06))
            yellow.addCurve(to: CGPoint(x: 1.28, y: 17.39), control1: CGPoint(x: 0.0, y: 13.94), control2: CGPoint(x: 0.46, y: 15.77))
            yellow.addLine(to: CGPoint(x: 5.28, y: 14.29))
            yellow.closeSubpath()
            context.fill(yellow.applying(transform), with: .color(Color(hexString: "FBBC05")))

            // Red
            var red = Path()
            red.move(to: CGPoint(x: 12.0, y: 4.76))
            red.addCurve(to: CGPoint(x: 16.58, y: 6.56), control1: CGPoint(x: 13.76, y: 4.76), control2: CGPoint(x: 15.34, y: 5.37))
            red.addLine(to: CGPoint(x: 20.02, y: 3.12))
            red.addCurve(to: CGPoint(x: 12.0, y: 0.0), control1: CGPoint(x: 17.95, y: 1.19), control2: CGPoint(x: 15.24, y: 0.0))
            red.addCurve(to: CGPoint(x: 1.28, y: 6.61), control1: CGPoint(x: 7.31, y: 0.0), control2: CGPoint(x: 3.25, y: 2.69))
            red.addLine(to: CGPoint(x: 5.28, y: 9.71))
            red.addCurve(to: CGPoint(x: 12.0, y: 4.76), control1: CGPoint(x: 6.23, y: 6.87), control2: CGPoint(x: 8.88, y: 4.76))
            red.closeSubpath()
            context.fill(red.applying(transform), with: .color(Color(hexString: "EA4335")))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct RemLogoBadge: View {
    var size: CGFloat = 28

    var body: some View {
        Group {
            if let brandImage = UIImage(named: "BrandMark") {
                Image(uiImage: brandImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                        .fill(RemColor.accent)
                    Text("r")
                        .font(.system(size: size * 0.68, weight: .regular, design: .serif))
                        .foregroundStyle(RemColor.onAccent)
                        .offset(y: -size * 0.03)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct RemCardSurface<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = 16
    var elevated: Bool = true
    @ViewBuilder var content: Content

    init(padding: CGFloat = 16, elevated: Bool = true, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.elevated = elevated
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RemRadius.lg, style: .continuous)
        content
            .padding(padding)
            .clipShape(shape)
            .background {
                if elevated {
                    shape
                        .fill(RemColor.surface)
                        .shadow(
                            color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.035),
                            radius: 6,
                            y: 2
                        )
                } else {
                    shape
                        .fill(RemColor.surface)
                }
            }
            .overlay(
                shape
                    .strokeBorder(
                        RemColor.border.opacity(colorScheme == .dark ? 0.72 : 0.65),
                        lineWidth: 0.5
                    )
            )
    }
}

struct RemGradeButtonStyle: ButtonStyle {
    let tint: Color
    let tintBg: Color
    var emphasized: Bool = false

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(tint: Color, tintBg: Color, emphasized: Bool = false) {
        self.tint = tint
        self.tintBg = tintBg
        self.emphasized = emphasized
    }

    func makeBody(configuration: Configuration) -> some View {
        let cornerRadius: CGFloat = 17
        let fillColor: Color = {
            if configuration.isPressed {
                return tint.opacity(0.20)
            }
            if emphasized {
                return tintBg
            }
            return reduceTransparency ? RemColor.surface : tintBg.opacity(0.45)
        }()
        let borderColor: Color = {
            if configuration.isPressed {
                return tint.opacity(0.55)
            }
            if emphasized {
                return tint.opacity(0.36)
            }
            return reduceTransparency ? RemColor.border : tint.opacity(0.18)
        }()

        configuration.label
            .frame(maxWidth: .infinity)
            .frame(minHeight: 54)
            .padding(.vertical, 6)
            .background(fillColor)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: emphasized ? 0.75 : 0.5)
            )
            .scaleEffect(configuration.isPressed ? 0.965 : 1.0)
            .animation(.easeOut(duration: 0.11), value: configuration.isPressed)
    }
}

struct RemToastOverlayModifier: ViewModifier {
    @Bindable var appState: AppState
    var enabled: Bool = true
    var bottomPadding: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if enabled, let toast = appState.toastMessage {
                    HStack(spacing: 10) {
                        Text(toast)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(RemColor.bg)
                            .lineLimit(2)
                            .accessibilityIdentifier("rem.toastMessage")
                        Spacer(minLength: 4)
                        Button("OK") {
                            appState.toastMessage = nil
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RemColor.bg.opacity(0.75))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(RemColor.text)
                    .clipShape(RoundedRectangle(cornerRadius: RemRadius.md, style: .continuous))
                    .shadow(color: Color.black.opacity(0.18), radius: 14, y: 4)
                    .frame(maxWidth: 480)
                    .padding(.horizontal, 16)
                    .padding(.bottom, bottomPadding)
                    .accessibilityIdentifier("rem.toast")
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onTapGesture {
                        appState.toastMessage = nil
                    }
                }
            }
            .animation(.easeOut(duration: 0.18), value: appState.toastMessage)
            .onChange(of: appState.toastMessage) { _, newValue in
                guard enabled, let message = newValue, !message.isEmpty else { return }
                AccessibilityNotification.Announcement(message).post()
            }
    }
}

extension View {
    func remToastOverlay(
        appState: AppState,
        enabled: Bool = true,
        bottomPadding: CGFloat = 16
    ) -> some View {
        modifier(RemToastOverlayModifier(appState: appState, enabled: enabled, bottomPadding: bottomPadding))
    }
}

struct RemPillBadge: View {
    enum Tone {
        case accent
        case good
        case hard
        case again
        case neutral
    }

    let text: String
    let tone: Tone

    private var fg: Color {
        switch tone {
        case .accent: return RemColor.accent
        case .good: return RemColor.good
        case .hard: return RemColor.hard
        case .again: return RemColor.again
        case .neutral: return RemColor.muted
        }
    }

    private var bg: Color {
        switch tone {
        case .accent: return RemColor.accentTint
        case .good: return RemColor.goodBg
        case .hard: return RemColor.hardBg
        case .again: return RemColor.againBg
        case .neutral: return RemColor.bgInset
        }
    }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(fg)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(bg)
            .clipShape(Capsule())
    }
}
