import SwiftUI
import UIKit

/// Native Apple semantic visual tokens shared across lightweight extensions (`RemWidgets`, `RemShareExtension`)
/// aligned with `RemColor` in `RemTokens.swift`.
public enum RemSharedColor {
    public static let bg = Color(uiColor: .systemBackground)
    public static let bgInset = Color(uiColor: .secondarySystemBackground)
    public static let groupedBg = Color(uiColor: .systemGroupedBackground)
    public static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    public static let border = Color(uiColor: .separator)
    public static let borderStrong = Color(uiColor: .opaqueSeparator)
    public static let text = Color(uiColor: .label)
    public static let muted = Color(uiColor: .secondaryLabel)
    public static let faint = Color(uiColor: .tertiaryLabel)

    public static let accent = dynamic(light: 0x5A47E8, dark: 0x6F5DF4)
    public static let onAccent = Color.white
    public static let accentTint = dynamic(
        light: UIColor(remSharedHex: 0x5A47E8, alpha: 0.11),
        dark: UIColor(remSharedHex: 0x6F5DF4, alpha: 0.20)
    )
    public static let again = dynamic(light: 0xC8232C, dark: 0xFF5C61)
    public static let againBg = dynamic(
        light: UIColor(remSharedHex: 0xC8232C, alpha: 0.11),
        dark: UIColor(remSharedHex: 0xFF5C61, alpha: 0.18)
    )
    public static let danger = again
    public static let good = dynamic(light: 0x137A47, dark: 0x34C77B)
    public static let goodBg = dynamic(
        light: UIColor(remSharedHex: 0x137A47, alpha: 0.11),
        dark: UIColor(remSharedHex: 0x34C77B, alpha: 0.18)
    )
    public static let hard = dynamic(light: 0xA35200, dark: 0xF59F3D)
    public static let hardBg = dynamic(
        light: UIColor(remSharedHex: 0xA35200, alpha: 0.11),
        dark: UIColor(remSharedHex: 0xF59F3D, alpha: 0.18)
    )

    public static let deckPalette: [String] = [
        "#5a47e8",
        "#1e9b5e",
        "#d97914",
        "#dc2a2f",
        "#3ba0e8",
        "#6f6965"
    ]

    public static func fromHex(_ hexString: String, fallback: Color = accent) -> Color {
        let cleaned = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else {
            return fallback
        }
        return Color(uiColor: UIColor(remSharedHex: value))
    }

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        dynamic(light: UIColor(remSharedHex: light), dark: UIColor(remSharedHex: dark))
    }

    private static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }
}

private extension UIColor {
    convenience init(remSharedHex hex: UInt32, alpha: CGFloat = 1.0) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b, alpha: alpha)
    }
}

public struct RemSharedLogoMark: View {
    public var size: CGFloat = 20
    public var isAccented: Bool = false

    public init(size: CGFloat = 20, isAccented: Bool = false) {
        self.size = size
        self.isAccented = isAccented
    }

    public var body: some View {
        ZStack {
            if isAccented {
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                    .fill(RemSharedColor.accent.opacity(0.18))
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                    .strokeBorder(RemSharedColor.accent.opacity(0.75), lineWidth: max(1, size * 0.06))
                Text("r")
                    .font(.system(size: size * 0.68, weight: .regular, design: .serif))
                    .foregroundStyle(RemSharedColor.accent)
                    .offset(y: -size * 0.03)
            } else {
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                    .fill(RemSharedColor.accent)
                Text("r")
                    .font(.system(size: size * 0.68, weight: .regular, design: .serif))
                    .foregroundStyle(RemSharedColor.onAccent)
                    .offset(y: -size * 0.03)
            }
        }
        .frame(width: size, height: size)
    }
}
