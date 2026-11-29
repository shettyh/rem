import SwiftUI
import UIKit

/// Quiet Paper visual tokens shared across lightweight extensions (`RemWidgets`, `RemShareExtension`)
/// without pulling in `RemApp`'s full view hierarchy or FFI types.
public enum RemSharedColor {
    public static let bg = dynamic(light: 0xFFFFFF, dark: 0x161413)
    public static let bgInset = dynamic(light: 0xF5F4F2, dark: 0x201E1C)
    public static let surface = dynamic(light: 0xFFFFFF, dark: 0x1B1918)
    public static let border = dynamic(light: 0xECEAE7, dark: 0x2B2825)
    public static let borderStrong = dynamic(light: 0xD9D6D2, dark: 0x3C3835)
    public static let text = dynamic(light: 0x1C1917, dark: 0xFAFAF9)
    public static let muted = dynamic(light: 0x6F6965, dark: 0xB0AAA5)
    public static let faint = dynamic(light: 0x8C8682, dark: 0x8F8984)

    public static let accent = dynamic(light: 0x5A47E8, dark: 0x8174FF)
    public static let accentTint = dynamic(
        light: UIColor(remSharedHex: 0x5A47E8, alpha: 0.11),
        dark: UIColor(remSharedHex: 0x8174FF, alpha: 0.18)
    )
    public static let good = dynamic(light: 0x1E9B5E, dark: 0x2FA86B)
    public static let goodBg = dynamic(
        light: UIColor(remSharedHex: 0x1E9B5E, alpha: 0.12),
        dark: UIColor(remSharedHex: 0x2FA86B, alpha: 0.18)
    )
    public static let hard = dynamic(light: 0xD97914, dark: 0xE8922E)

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
                    .foregroundStyle(Color.white)
                    .offset(y: -size * 0.03)
            }
        }
        .frame(width: size, height: size)
    }
}
