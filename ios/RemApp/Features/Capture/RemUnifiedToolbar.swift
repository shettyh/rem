import Observation
import SwiftUI
import UIKit

// MARK: - Unified Viewport Metrics

/// Single responsive breakpoint model shared across Capture, Image Occlusion, and Share UI.
/// Always compute from unobstructed container bounds (`.ignoresSafeArea(.keyboard)`) so
/// presenting the software keyboard never mutates `isShortViewport` or jumps bar height.
struct RemViewportMetrics: Equatable {
    let width: CGFloat
    let unobstructedHeight: CGFloat

    init(width: CGFloat = 393, unobstructedHeight: CGFloat = 852) {
        self.width = max(0, width)
        self.unobstructedHeight = max(0, unobstructedHeight)
    }

    init(size: CGSize) {
        self.init(width: size.width, unobstructedHeight: size.height)
    }

    /// Duo unfolded (`820pt`), iPad `.page` sheets (`~704–760pt`), and full iPad widths.
    var isRegularWidth: Bool { width >= 680 }

    /// 320pt iPad Slide Over and very narrow split panes.
    var isNarrowSlideOver: Bool { width < 360 }

    /// Duo wide-short (`820×669pt`), iPhone SE (`667pt`), and compact landscape panes.
    var isShortViewport: Bool { unobstructedHeight < 680 }

    /// iPhone landscape (`height ~375–430pt`): flushes the capsule to a sleek docked bar
    /// with `0pt` outer cushion to preserve vertical editing room.
    var isUltraShortLandscape: Bool { unobstructedHeight < 500 }

    var barHeight: CGFloat {
        if isUltraShortLandscape { return 38 }
        if isShortViewport { return 40 }
        return 46
    }

    var outerBottomPadding: CGFloat {
        if isUltraShortLandscape { return 0 }
        if isShortViewport { return 4 }
        return 6
    }

    var outerTopPadding: CGFloat {
        isUltraShortLandscape ? 0 : 4
    }

    /// Horizontal cap for the content-hugging floating capsule on regular widths.
    var capsuleMaxWidth: CGFloat {
        min(max(0, width - 24), 660)
    }

    /// Approximate total vertical chrome reserved at the bottom when the toolbar is shown.
    var reservedBottomChromeHeight: CGFloat {
        barHeight + outerTopPadding + outerBottomPadding
    }
}

private struct RemUnobstructedViewportReaderModifier: ViewModifier {
    let onChange: (RemViewportMetrics) -> Void

    func body(content: Content) -> some View {
        content
            .background(
                Color.clear
                    .ignoresSafeArea(.keyboard)
                    .onGeometryChange(for: CGSize.self) { proxy in
                        CGSize(
                            width: proxy.size.width.rounded(),
                            height: proxy.size.height.rounded()
                        )
                    } action: { next in
                        guard next.width >= 1, next.height >= 1 else { return }
                        onChange(RemViewportMetrics(size: next))
                    }
            )
    }
}

extension View {
    /// Measures container size ignoring software-keyboard safe area so viewport metrics stay stable.
    func onRemUnobstructedViewportChange(
        _ onChange: @escaping (RemViewportMetrics) -> Void
    ) -> some View {
        modifier(RemUnobstructedViewportReaderModifier(onChange: onChange))
    }
}

// MARK: - Live Software Keyboard Observer

/// Tracks whether an on-screen software keyboard (docked or iPad floating mini keyboard)
/// is currently visible, decoupling the Hide Keyboard button from `horizontalSizeClass`.
@MainActor
@Observable
final class KeyboardObserver {
    private(set) var isSoftwareKeyboardVisible: Bool = false

    @ObservationIgnored
    nonisolated(unsafe) private var notificationTokens: [NSObjectProtocol] = []

    init(observeNotifications: Bool = true) {
        guard observeNotifications else { return }
        let center = NotificationCenter.default

        let changeToken = center.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let endFrame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
            Task { @MainActor [weak self] in
                guard let self, let endFrame else { return }
                let windowFrame = Self.activeWindowScreenFrame()
                self.isSoftwareKeyboardVisible = Self.classifySoftwareKeyboard(
                    endFrame: endFrame,
                    windowFrame: windowFrame
                )
            }
        }

        let hideToken = center.addObserver(
            forName: UIResponder.keyboardWillHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isSoftwareKeyboardVisible = false
            }
        }

        notificationTokens = [changeToken, hideToken]
    }

    deinit {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    /// Pure classifier distinguishing full docked or iPad floating software keyboards
    /// from collapsed hardware-keyboard shortcut pills (~55pt) or off-screen frames.
    nonisolated static func classifySoftwareKeyboard(
        endFrame: CGRect,
        windowFrame: CGRect
    ) -> Bool {
        guard !endFrame.isEmpty, endFrame.height > 100 else { return false }
        if !windowFrame.isEmpty {
            let intersectsWindow = endFrame.intersects(windowFrame)
            let isFloatingIPadKeyboard = endFrame.height > 120
                && endFrame.width > 200
                && endFrame.width < windowFrame.width
            return intersectsWindow || isFloatingIPadKeyboard
        }
        return endFrame.height > 120
    }

    func setSoftwareKeyboardVisibleForTesting(_ visible: Bool) {
        isSoftwareKeyboardVisible = visible
    }

    private static func activeWindowScreenFrame() -> CGRect {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        if let keyWindow = activeScene?.windows.first(where: { $0.isKeyWindow }) ?? activeScene?.windows.first {
            return keyWindow.convert(keyWindow.bounds, to: nil)
        }
        return activeScene?.screen.bounds ?? .zero
    }
}

// MARK: - Unified Capsule Toolbar Shell

/// Shared Concept A+ floating capsule toolbar (and ultra-short landscape flush bar).
/// Used across text capture, Markdown formatting, and in-sheet Image Occlusion editing.
struct RemUnifiedCapsuleToolbar<Leading: View, Center: View, Trailing: View>: View {
    let metrics: RemViewportMetrics
    var accessibilityLabel: String = "Editor toolbar"
    var centerScrollsOnCompact: Bool = false
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let center: () -> Center
    @ViewBuilder let trailing: () -> Trailing

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var prefersOpaqueChrome: Bool {
        reduceTransparency || colorSchemeContrast == .increased
    }

    private var isTightCompactWidth: Bool {
        metrics.isNarrowSlideOver || (!metrics.isRegularWidth && metrics.width < 385)
    }

    private var horizontalItemSpacing: CGFloat {
        isTightCompactWidth ? 2 : 4
    }

    private var innerHorizontalPadding: CGFloat {
        isTightCompactWidth ? 6 : 8
    }

    var body: some View {
        Group {
            if metrics.isUltraShortLandscape {
                dockedBar
            } else if metrics.isRegularWidth {
                regularFloatingCapsule
            } else {
                compactFloatingCapsule
            }
        }
        .dynamicTypeSize(.medium ... .xxxLarge)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22, extraBounce: 0.04), value: metrics.isUltraShortLandscape)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22, extraBounce: 0.04), value: metrics.isRegularWidth)
    }

    private var dockedBar: some View {
        VStack(spacing: 0) {
            Divider().overlay(RemColor.border)
            HStack(spacing: horizontalItemSpacing) {
                leading()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: horizontalItemSpacing) {
                        center()
                    }
                    .frame(height: metrics.barHeight)
                }
                .frame(maxWidth: .infinity)
                .frame(height: metrics.barHeight)
                trailing()
            }
            .padding(.horizontal, 10)
            .frame(height: metrics.barHeight)
            .remReadableMeasure(RemLayout.readingMeasure)
            .background(prefersOpaqueChrome ? RemColor.surface : RemColor.chrome)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var regularFloatingCapsule: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            Group {
                if dynamicTypeSize >= .xxLarge {
                    HStack(spacing: 4) {
                        leading()
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                center()
                            }
                            .frame(height: metrics.barHeight)
                        }
                        .frame(height: metrics.barHeight)
                        trailing()
                    }
                    .frame(maxWidth: metrics.capsuleMaxWidth)
                } else {
                    HStack(spacing: 4) {
                        leading()
                        center()
                        trailing()
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: metrics.barHeight)
            .modifier(RemCapsuleSurfaceModifier(
                prefersOpaque: prefersOpaqueChrome,
                colorScheme: colorScheme
            ))
            Spacer(minLength: 0)
        }
        .padding(.top, metrics.outerTopPadding)
        .padding(.bottom, metrics.outerBottomPadding)
        .frame(height: metrics.reservedBottomChromeHeight)
    }

    private var compactFloatingCapsule: some View {
        let useCompactScroll = centerScrollsOnCompact
            || metrics.isNarrowSlideOver
            || dynamicTypeSize >= .xLarge
        return HStack(spacing: horizontalItemSpacing) {
            leading()
            if useCompactScroll {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: horizontalItemSpacing) {
                        center()
                    }
                    .padding(.horizontal, 4)
                    .frame(height: metrics.barHeight)
                }
                .mask(
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 8)
                        Rectangle().fill(.black)
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 8)
                    }
                )
                .frame(minWidth: 0, maxWidth: .infinity)
                .frame(height: metrics.barHeight)
            } else {
                HStack(spacing: horizontalItemSpacing) {
                    center()
                }
                .frame(minWidth: 0, maxWidth: .infinity)
                .frame(height: metrics.barHeight)
            }
            trailing()
        }
        .padding(.horizontal, innerHorizontalPadding)
        .frame(minWidth: 0, maxWidth: .infinity)
        .frame(height: metrics.barHeight)
        .modifier(RemCapsuleSurfaceModifier(
            prefersOpaque: prefersOpaqueChrome,
            colorScheme: colorScheme
        ))
        .frame(minWidth: 0, maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.top, metrics.outerTopPadding)
        .padding(.bottom, metrics.outerBottomPadding)
    }
}

private struct RemCapsuleSurfaceModifier: ViewModifier {
    let prefersOpaque: Bool
    let colorScheme: ColorScheme

    func body(content: Content) -> some View {
        if prefersOpaque {
            content
                .background(RemColor.surface, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(RemColor.borderStrong, lineWidth: 1)
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.10),
                    radius: 12,
                    y: 4
                )
        } else {
            glassSurface(content)
        }
    }

    @ViewBuilder
    private func glassSurface(_ content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular, in: Capsule())
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.08),
                    radius: 14,
                    y: 5
                )
        } else {
            content
                .background {
                    ZStack {
                        Capsule().fill(.ultraThinMaterial)
                        Capsule().fill(RemColor.chrome.opacity(colorScheme == .dark ? 0.62 : 0.72))
                    }
                }
                .overlay(
                    Capsule()
                        .strokeBorder(
                            colorScheme == .dark
                                ? Color.white.opacity(0.13)
                                : RemColor.borderStrong.opacity(0.85),
                            lineWidth: 0.5
                        )
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.48 : 0.11),
                    radius: 16,
                    y: 6
                )
        }
    }
}

// MARK: - Reusable Toolbar Controls

struct RemToolbarDivider: View {
    var body: some View {
        Rectangle()
            .fill(RemColor.borderStrong.opacity(0.65))
            .frame(width: 1, height: 18)
            .padding(.horizontal, 2)
            .accessibilityHidden(true)
    }
}

struct RemToolbarIconButton: View {
    enum Glyph {
        case systemImage(String)
        case text(String, monospaced: Bool = false)
    }

    let glyph: Glyph
    let label: String
    var tooltip: String? = nil
    var isActive: Bool = false
    var isDestructive: Bool = false
    var isDisabled: Bool = false
    var tint: Color? = nil
    var barHeight: CGFloat = 46
    var compact: Bool = false
    let action: () -> Void

    init(
        systemName: String,
        label: String,
        tooltip: String? = nil,
        isActive: Bool = false,
        isDestructive: Bool = false,
        isDisabled: Bool = false,
        tint: Color? = nil,
        barHeight: CGFloat = 46,
        compact: Bool = false,
        action: @escaping () -> Void
    ) {
        self.glyph = .systemImage(systemName)
        self.label = label
        self.tooltip = tooltip
        self.isActive = isActive
        self.isDestructive = isDestructive
        self.isDisabled = isDisabled
        self.tint = tint
        self.barHeight = barHeight
        self.compact = compact
        self.action = action
    }

    init(
        text: String,
        monospaced: Bool = false,
        label: String,
        tooltip: String? = nil,
        isActive: Bool = false,
        isDestructive: Bool = false,
        isDisabled: Bool = false,
        tint: Color? = nil,
        barHeight: CGFloat = 46,
        compact: Bool = false,
        action: @escaping () -> Void
    ) {
        self.glyph = .text(text, monospaced: monospaced)
        self.label = label
        self.tooltip = tooltip
        self.isActive = isActive
        self.isDestructive = isDestructive
        self.isDisabled = isDisabled
        self.tint = tint
        self.barHeight = barHeight
        self.compact = compact
        self.action = action
    }

    private var foregroundColor: Color {
        if isDisabled { return RemColor.faint.opacity(0.55) }
        if isDestructive { return RemColor.danger }
        if isActive { return tint ?? RemColor.accent }
        return tint ?? RemColor.text
    }

    private var activeBackground: Color {
        guard isActive else { return .clear }
        return isDestructive ? RemColor.againBg : RemColor.accentTint
    }

    private var activeBorderColor: Color {
        guard isActive else { return .clear }
        return isDestructive ? RemColor.danger.opacity(0.28) : (tint ?? RemColor.accent).opacity(0.28)
    }

    private var visualWidth: CGFloat { compact ? 32 : 34 }
    private var hitWidth: CGFloat { compact ? 38 : 40 }
    private var hitHeight: CGFloat { max(barHeight, 38) }

    var body: some View {
        Button(action: action) {
            glyphView
                .foregroundStyle(foregroundColor)
                .frame(width: visualWidth, height: min(32, max(28, barHeight - 8)))
                .background(activeBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(activeBorderColor, lineWidth: 0.75)
                )
                .frame(minWidth: hitWidth, minHeight: hitHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .hoverEffect(.highlight)
        .help(tooltip ?? label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            largeContentViewerLabel
        }
    }

    @ViewBuilder
    private var glyphView: some View {
        switch glyph {
        case .systemImage(let name):
            Image(systemName: name)
                .font(.system(size: compact ? 14.5 : 15.5, weight: .semibold))
        case .text(let value, let monospaced):
            Text(value)
                .font(.system(
                    size: monospaced ? (compact ? 12.5 : 13.5) : (compact ? 14 : 15),
                    weight: monospaced ? .bold : .semibold,
                    design: monospaced ? .monospaced : .default
                ))
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var largeContentViewerLabel: some View {
        switch glyph {
        case .systemImage(let name):
            Label(label, systemImage: name)
        case .text:
            Text(label)
        }
    }
}

struct RemToolbarPillButton: View {
    enum Style {
        case subtle
        case accent
        case destructive
    }

    let title: String?
    let systemImage: String?
    let accessibilityLabel: String
    var tooltip: String? = nil
    var style: Style = .subtle
    var isDisabled: Bool = false
    var barHeight: CGFloat = 46
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var showTitle: Bool {
        guard let title, !title.isEmpty else { return false }
        if (dynamicTypeSize.isAccessibilitySize || dynamicTypeSize >= .xxLarge) && systemImage != nil {
            return false
        }
        return true
    }

    private var foregroundColor: Color {
        if isDisabled { return RemColor.faint.opacity(0.55) }
        switch style {
        case .subtle: return RemColor.text
        case .accent: return RemColor.accent
        case .destructive: return RemColor.danger
        }
    }

    private var backgroundColor: Color {
        if isDisabled { return RemColor.bgInset.opacity(0.55) }
        switch style {
        case .subtle: return RemColor.bgInset
        case .accent: return RemColor.accentTint
        case .destructive: return RemColor.againBg
        }
    }

    private var borderColor: Color {
        switch style {
        case .subtle: return RemColor.border
        case .accent: return RemColor.accent.opacity(0.22)
        case .destructive: return RemColor.danger.opacity(0.22)
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11.5, weight: .bold))
                }
                if showTitle, let title {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, showTitle ? 10 : 9)
            .frame(height: min(32, max(28, barHeight - 10)))
            .background(backgroundColor, in: Capsule())
            .overlay(Capsule().strokeBorder(borderColor, lineWidth: 0.75))
            .frame(minWidth: 38, minHeight: max(barHeight, 38))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .hoverEffect(.highlight)
        .help(tooltip ?? accessibilityLabel)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityShowsLargeContentViewer {
            if let systemImage {
                Label(accessibilityLabel, systemImage: systemImage)
            } else {
                Text(accessibilityLabel)
            }
        }
    }
}

struct RemToolbarSegmentedOption<Value: Hashable>: Identifiable {
    let value: Value
    let systemImage: String
    let label: String
    var shortTitle: String? = nil

    var id: Value { value }
}

struct RemToolbarSegmentedToggle<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [RemToolbarSegmentedOption<Value>]
    var showTitles: Bool = false
    var barHeight: CGFloat = 46

    @Namespace private var pillNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = selection == option.value
                Button {
                    if reduceMotion {
                        selection = option.value
                    } else {
                        withAnimation(.snappy(duration: 0.2, extraBounce: 0.05)) {
                            selection = option.value
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: option.systemImage)
                            .font(.system(size: 13.5, weight: .semibold))
                        if showTitles, let title = option.shortTitle {
                            Text(title)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(isSelected ? RemColor.accent : RemColor.muted)
                    .padding(.horizontal, showTitles ? 8 : 7)
                    .frame(minWidth: showTitles ? 44 : 32, minHeight: min(30, max(26, barHeight - 12)))
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(RemColor.surface)
                                .overlay(
                                    Capsule()
                                        .strokeBorder(RemColor.accent.opacity(0.24), lineWidth: 0.75)
                                )
                                .shadow(color: Color.black.opacity(0.06), radius: 2, y: 1)
                                .matchedGeometryEffect(id: "remToolbarSegmentPill", in: pillNamespace)
                        }
                    }
                    .frame(minHeight: max(barHeight - 4, 36))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel(option.label)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityShowsLargeContentViewer {
                    Label(option.label, systemImage: option.systemImage)
                }
            }
        }
        .padding(3)
        .background(RemColor.bgInset, in: Capsule())
        .overlay(Capsule().strokeBorder(RemColor.border, lineWidth: 0.75))
    }
}
