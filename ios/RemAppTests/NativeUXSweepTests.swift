import SwiftUI
import UIKit
import XCTest
@testable import rem

/// Native Apple design language, extended iPad/Split View layout, Dynamic Type,
/// and shared extension rendering invariant tests.
final class NativeUXSweepTests: XCTestCase {
    override func setUp() {
        super.setUp()
        UIView.setAnimationsEnabled(false)
    }

    override func tearDown() {
        UIView.setAnimationsEnabled(true)
        super.tearDown()
    }

    // MARK: - Viewport & Hosting Helpers

    private struct SweepViewport {
        let name: String
        let size: CGSize
        let horizontalSizeClass: UIUserInterfaceSizeClass
        let verticalSizeClass: UIUserInterfaceSizeClass

        static let iphone = SweepViewport(
            name: "iphone",
            size: CGSize(width: 393, height: 852),
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular
        )
        static let ipadPortrait = SweepViewport(
            name: "ipad-portrait",
            size: CGSize(width: 834, height: 1194),
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular
        )
        static let ipad13Landscape = SweepViewport(
            name: "ipad-13-landscape",
            size: CGSize(width: 1366, height: 1024),
            horizontalSizeClass: .regular,
            verticalSizeClass: .regular
        )
        static let ipadSplitHalf = SweepViewport(
            name: "ipad-split-half",
            size: CGSize(width: 507, height: 1024),
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular
        )
        static let ipadSlideOver = SweepViewport(
            name: "ipad-slide-over",
            size: CGSize(width: 375, height: 1024),
            horizontalSizeClass: .compact,
            verticalSizeClass: .regular
        )
    }

    private func makeTempStore() throws -> (URL, RemStore) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rem-native-ux-sweep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbPath = dir.appendingPathComponent("collection.sqlite3").path
        let store = try RemStore(dbPath: dbPath, credentialStore: InMemoryCredentialStore())
        addTeardownBlock { @MainActor [weak store] in
            // Allow UIKit/SwiftUI teardown and cancelled `.task` closures to release
            // AppState/RemStore before unlinking SQLite files in `dir`.
            for _ in 0..<40 where store != nil {
                try? await Task.sleep(for: .milliseconds(25))
            }
            try? FileManager.default.removeItem(at: dir)
        }
        return (dir, store)
    }

    private static func swiftUISizeClass(_ sizeClass: UIUserInterfaceSizeClass) -> UserInterfaceSizeClass {
        sizeClass == .regular ? .regular : .compact
    }

    private static func traitCollection(
        style: UIUserInterfaceStyle,
        level: UIUserInterfaceLevel = .base,
        contrast: UIAccessibilityContrast = .normal
    ) -> UITraitCollection {
        UITraitCollection { traits in
            traits.userInterfaceStyle = style
            traits.userInterfaceLevel = level
            traits.accessibilityContrast = contrast
        }
    }

    private static func resolvedRGBA(
        _ color: Color,
        traits: UITraitCollection
    ) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        resolvedRGBA(UIColor(color), traits: traits)
    }

    private static func resolvedRGBA(
        _ uiColor: UIColor,
        traits: UITraitCollection
    ) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        let resolved = uiColor.resolvedColor(with: traits)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if resolved.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return (min(max(r, 0), 1), min(max(g, 0), 1), min(max(b, 0), 1), min(max(a, 0), 1))
        }
        var white: CGFloat = 0
        if resolved.getWhite(&white, alpha: &a) {
            let clamped = min(max(white, 0), 1)
            return (clamped, clamped, clamped, min(max(a, 0), 1))
        }
        return (0, 0, 0, 1)
    }

    private static func relativeLuminance(r: CGFloat, g: CGFloat, b: CGFloat) -> CGFloat {
        func linearize(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    private static func composite(
        fg: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat),
        over bg: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)
    ) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let alpha = fg.a
        return (
            fg.r * alpha + bg.r * (1 - alpha),
            fg.g * alpha + bg.g * (1 - alpha),
            fg.b * alpha + bg.b * (1 - alpha)
        )
    }

    private static func contrastRatio(
        foreground: Color,
        background: Color,
        traits: UITraitCollection
    ) -> CGFloat {
        contrastRatio(
            foreground: UIColor(foreground),
            background: UIColor(background),
            traits: traits
        )
    }

    private static func contrastRatio(
        foreground: UIColor,
        background: UIColor,
        traits: UITraitCollection
    ) -> CGFloat {
        let bg = resolvedRGBA(background, traits: traits)
        let fgRaw = resolvedRGBA(foreground, traits: traits)
        let fg = composite(fg: fgRaw, over: bg)
        let l1 = relativeLuminance(r: fg.r, g: fg.g, b: fg.b)
        let l2 = relativeLuminance(r: bg.r, g: bg.g, b: bg.b)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    @MainActor
    private func hostAndInspect<V: View>(
        _ view: V,
        viewport: SweepViewport,
        interfaceStyle: UIUserInterfaceStyle,
        contentSizeCategory: UIContentSizeCategory = .large,
        dynamicTypeSize: DynamicTypeSize = .large,
        settleMs: UInt64 = 100,
        renderScale: CGFloat = 1.0,
        inspect: ((UIViewController, UIView, UIImage) throws -> Void)? = nil
    ) async throws -> UIImage {
        let wrapped = view
            .environment(\.horizontalSizeClass, Self.swiftUISizeClass(viewport.horizontalSizeClass))
            .environment(\.verticalSizeClass, Self.swiftUISizeClass(viewport.verticalSizeClass))
            .environment(\.colorScheme, interfaceStyle == .dark ? .dark : .light)
            .environment(\.dynamicTypeSize, dynamicTypeSize)

        let controller = UIHostingController(rootView: wrapped)
        controller.overrideUserInterfaceStyle = interfaceStyle
        controller.traitOverrides.userInterfaceStyle = interfaceStyle
        controller.traitOverrides.horizontalSizeClass = viewport.horizontalSizeClass
        controller.traitOverrides.verticalSizeClass = viewport.verticalSizeClass
        controller.traitOverrides.preferredContentSizeCategory = contentSizeCategory

        let windowScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let window = windowScene.map { UIWindow(windowScene: $0) }
            ?? UIWindow(frame: CGRect(origin: .zero, size: viewport.size))
        window.frame = CGRect(origin: .zero, size: viewport.size)
        window.overrideUserInterfaceStyle = interfaceStyle
        window.traitOverrides.userInterfaceStyle = interfaceStyle
        window.traitOverrides.horizontalSizeClass = viewport.horizontalSizeClass
        window.traitOverrides.verticalSizeClass = viewport.verticalSizeClass
        window.traitOverrides.preferredContentSizeCategory = contentSizeCategory
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            controller.view.endEditing(true)
            window.isHidden = true
            window.rootViewController = nil
            window.windowScene = nil
            CATransaction.flush()
        }

        controller.view.frame = CGRect(origin: .zero, size: viewport.size)
        window.setNeedsLayout()
        window.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(settleMs))
        window.setNeedsLayout()
        window.layoutIfNeeded()

        let format = UIGraphicsImageRendererFormat()
        format.scale = renderScale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: viewport.size, format: format)
        let image = renderer.image { ctx in
            let drew = window.drawHierarchy(in: CGRect(origin: .zero, size: viewport.size), afterScreenUpdates: true)
            if !drew {
                window.layer.render(in: ctx.cgContext)
            }
        }

        try inspect?(controller, window, image)
        return image
    }

    private func luminanceStats(of cgImage: CGImage) -> (mean: Double, range: Double)? {
        guard cgImage.width > 0, cgImage.height > 0 else { return nil }
        let sampleW = min(96, cgImage.width)
        let sampleH = min(96, cgImage.height)

        var pixels = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        var minLum = 255.0
        var maxLum = 0.0
        var totalLum = 0.0
        let samples = sampleW * sampleH
        for i in 0..<samples {
            let offset = i * 4
            let r = Double(pixels[offset])
            let g = Double(pixels[offset + 1])
            let b = Double(pixels[offset + 2])
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            minLum = min(minLum, lum)
            maxLum = max(maxLum, lum)
            totalLum += lum
        }
        guard samples > 0 else { return nil }
        return (mean: totalLum / Double(samples), range: maxLum - minLum)
    }

    /// Renders a SwiftUI view via `ImageRenderer`, retrying if a cold CI simulator
    /// Metal pipeline compilation timeout causes a transient blank frame.
    @MainActor
    private func renderImageWithRetry<V: View>(
        _ content: V,
        size: CGSize,
        scale: CGFloat = 2.0,
        maxAttempts: Int = 4
    ) async -> UIImage? {
        var lastImage: UIImage?
        for attempt in 1...max(1, maxAttempts) {
            let renderer = ImageRenderer(content: content)
            renderer.proposedSize = ProposedViewSize(size)
            renderer.scale = scale
            if let image = renderer.uiImage {
                lastImage = image
                if let cgImage = image.cgImage,
                   let stats = luminanceStats(of: cgImage),
                   stats.range > 6.0 {
                    return image
                }
            }
            if attempt < maxAttempts {
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        return lastImage
    }

    private func inspectImageNonEmpty(
        _ image: UIImage,
        expectedSize: CGSize,
        label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> Double {
        XCTAssertEqual(image.size.width, expectedSize.width, accuracy: 2.0, "\(label): width mismatch", file: file, line: line)
        XCTAssertEqual(image.size.height, expectedSize.height, accuracy: 2.0, "\(label): height mismatch", file: file, line: line)
        let cgImage = try XCTUnwrap(image.cgImage, "\(label): missing CGImage", file: file, line: line)
        XCTAssertGreaterThan(cgImage.width, 0, "\(label): zero pixel width", file: file, line: line)
        XCTAssertGreaterThan(cgImage.height, 0, "\(label): zero pixel height", file: file, line: line)

        guard let stats = luminanceStats(of: cgImage) else {
            XCTFail("\(label): failed to create bitmap context", file: file, line: line)
            return 0
        }
        XCTAssertGreaterThan(stats.range, 6.0, "\(label): rendered blank or single flat color", file: file, line: line)
        return stats.mean
    }

    private func exportScreenshotIfConfigured(_ image: UIImage, filename: String) {
        guard let dirPath = ProcessInfo.processInfo.environment["REM_RENDER_SCREENSHOT_DIR"],
              !dirPath.isEmpty,
              let png = image.pngData() else {
            return
        }
        let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        try? png.write(to: dirURL.appendingPathComponent(filename), options: .atomic)
    }

    @MainActor
    private func visibleSubviews(in root: UIView) -> [UIView] {
        var result: [UIView] = []
        var queue: [UIView] = [root]
        var idx = 0
        while idx < queue.count {
            let current = queue[idx]
            idx += 1
            if current !== root && (current.isHidden || current.alpha < 0.01) {
                continue
            }
            result.append(current)
            queue.append(contentsOf: current.subviews)
        }
        return result
    }

    @MainActor
    private func allViewControllers(from root: UIViewController) -> [UIViewController] {
        var result: [UIViewController] = []
        var queue: [UIViewController] = [root]
        var seen = Set<ObjectIdentifier>()
        var idx = 0
        while idx < queue.count {
            let current = queue[idx]
            idx += 1
            guard seen.insert(ObjectIdentifier(current)).inserted else { continue }
            result.append(current)
            queue.append(contentsOf: current.children)
            if let presented = current.presentedViewController {
                queue.append(presented)
            }
        }
        return result
    }

    @MainActor
    private func isInsideHorizontalScrollView(_ view: UIView, root: UIView) -> Bool {
        var ancestor = view.superview
        while let current = ancestor, current !== root {
            if let scroll = current as? UIScrollView,
               !(scroll is UICollectionView),
               !(scroll is UITableView),
               scroll.contentSize.width > scroll.bounds.width + 2 {
                return true
            }
            ancestor = current.superview
        }
        return false
    }

    @MainActor
    private func assertNoHorizontalClipping(
        in root: UIView,
        viewport: SweepViewport,
        context: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let views = visibleSubviews(in: root)
        for view in views {
            let isCheckedElement = (view is UICollectionViewCell)
                || (view is UITableViewCell)
                || (view is UIButton)
                || (view is UISearchBar)
                || (view is UITextField)
            guard isCheckedElement else { continue }
            guard !isInsideHorizontalScrollView(view, root: root) else { continue }

            let frame = view.convert(view.bounds, to: root)
            guard frame.width > 4, frame.height > 4 else { continue }
            // Only validate elements currently inside the visible vertical band.
            guard frame.maxY > 0, frame.minY < viewport.size.height else { continue }

            XCTAssertGreaterThanOrEqual(
                frame.minX,
                -2.0,
                "\(context) (\(viewport.name)): \(type(of: view)) clipped left at minX=\(frame.minX)",
                file: file,
                line: line
            )
            XCTAssertLessThanOrEqual(
                frame.maxX,
                viewport.size.width + 2.0,
                "\(context) (\(viewport.name)): \(type(of: view)) clipped right at maxX=\(frame.maxX) > \(viewport.size.width)",
                file: file,
                line: line
            )
        }
    }

    // MARK: - 1. Native Semantic Colors, WCAG AA Contrast & Dark Mode Elevation

    func testRemColorContrastAndNativeElevationInvariants() {
        let lightBase = Self.traitCollection(style: .light, level: .base)
        let darkBase = Self.traitCollection(style: .dark, level: .base)
        let darkElevated = Self.traitCollection(style: .dark, level: .elevated)
        let lightHighContrast = Self.traitCollection(style: .light, level: .base, contrast: .high)
        let darkHighContrast = Self.traitCollection(style: .dark, level: .base, contrast: .high)

        for (modeName, traits, highContrastTraits, minMutedContrast) in [
            ("light", lightBase, lightHighContrast, CGFloat(3.2)),
            ("dark", darkBase, darkHighContrast, CGFloat(4.5)),
        ] {
            // Primary & secondary text contrast against backgrounds & card surfaces.
            // Native UIKit `UIColor.secondaryLabel` resolves ~3.44:1 on light systemBackground
            // and ~5.95:1 on dark secondarySystemGroupedBackground, increasing under High Contrast.
            XCTAssertGreaterThanOrEqual(
                Self.contrastRatio(foreground: RemColor.text, background: RemColor.bg, traits: traits),
                7.0,
                "\(modeName): RemColor.text on RemColor.bg must meet WCAG AAA (>= 7.0)"
            )
            XCTAssertGreaterThanOrEqual(
                Self.contrastRatio(foreground: RemColor.text, background: RemColor.surface, traits: traits),
                7.0,
                "\(modeName): RemColor.text on RemColor.surface must meet WCAG AAA (>= 7.0)"
            )
            let mutedOnBg = Self.contrastRatio(foreground: RemColor.muted, background: RemColor.bg, traits: traits)
            let mutedOnSurface = Self.contrastRatio(foreground: RemColor.muted, background: RemColor.surface, traits: traits)
            XCTAssertGreaterThanOrEqual(
                mutedOnBg,
                minMutedContrast,
                "\(modeName): RemColor.muted on RemColor.bg must meet >= \(minMutedContrast)"
            )
            XCTAssertGreaterThanOrEqual(
                mutedOnSurface,
                minMutedContrast,
                "\(modeName): RemColor.muted on RemColor.surface must meet >= \(minMutedContrast)"
            )
            let mutedHighContrastOnBg = Self.contrastRatio(
                foreground: RemColor.muted,
                background: RemColor.bg,
                traits: highContrastTraits
            )
            XCTAssertGreaterThanOrEqual(
                mutedHighContrastOnBg,
                mutedOnBg,
                "\(modeName): RemColor.muted contrast must not regress under accessibilityContrast == .high"
            )

            // Prominent CTA button contrast: both RemColor.onAccent and white text (used by
            // SwiftUI `.borderedProminent`) must satisfy WCAG AA >= 4.5:1 on RemColor.accent.
            XCTAssertGreaterThanOrEqual(
                Self.contrastRatio(foreground: RemColor.onAccent, background: RemColor.accent, traits: traits),
                4.5,
                "\(modeName): RemColor.onAccent on RemColor.accent must meet WCAG AA (>= 4.5)"
            )
            XCTAssertGreaterThanOrEqual(
                Self.contrastRatio(foreground: UIColor.white, background: UIColor(RemColor.accent), traits: traits),
                4.5,
                "\(modeName): White label on RemColor.accent (.borderedProminent) must meet WCAG AA (>= 4.5)"
            )

            // Search highlight text contrast on surface.
            XCTAssertGreaterThanOrEqual(
                Self.contrastRatio(foreground: RemColor.searchHighlightText, background: RemColor.surface, traits: traits),
                4.5,
                "\(modeName): RemColor.searchHighlightText on RemColor.surface must meet WCAG AA (>= 4.5)"
            )

            // Semantic grade accents must satisfy WCAG AA (>= 4.5:1) against surfaces in both modes.
            for (gradeName, gradeColor) in [
                ("again", RemColor.again),
                ("hard", RemColor.hard),
                ("good", RemColor.good),
            ] {
                XCTAssertGreaterThanOrEqual(
                    Self.contrastRatio(foreground: gradeColor, background: RemColor.surface, traits: traits),
                    4.5,
                    "\(modeName): RemColor.\(gradeName) on RemColor.surface must meet WCAG AA (>= 4.5)"
                )
            }
            XCTAssertGreaterThanOrEqual(
                Self.contrastRatio(foreground: RemColor.easy, background: RemColor.surface, traits: traits),
                3.0,
                "\(modeName): RemColor.easy on RemColor.surface must meet >= 3.0 UI contrast"
            )

            // RemSharedColor (Widgets & Share Sheet) maintains matching readability, accent, and grade contrast.
            for (gradeName, gradeColor) in [
                ("again", RemSharedColor.again),
                ("hard", RemSharedColor.hard),
                ("good", RemSharedColor.good),
            ] {
                XCTAssertGreaterThanOrEqual(
                    Self.contrastRatio(foreground: gradeColor, background: RemSharedColor.surface, traits: traits),
                    4.5,
                    "\(modeName): RemSharedColor.\(gradeName) on RemSharedColor.surface must meet WCAG AA (>= 4.5)"
                )
            }
            XCTAssertGreaterThanOrEqual(
                Self.contrastRatio(foreground: RemSharedColor.text, background: RemSharedColor.bg, traits: traits),
                7.0,
                "\(modeName): RemSharedColor.text on RemSharedColor.bg must meet >= 7.0"
            )
            XCTAssertGreaterThanOrEqual(
                Self.contrastRatio(foreground: RemSharedColor.muted, background: RemSharedColor.surface, traits: traits),
                minMutedContrast,
                "\(modeName): RemSharedColor.muted on RemSharedColor.surface must meet >= \(minMutedContrast)"
            )
            XCTAssertGreaterThanOrEqual(
                Self.contrastRatio(foreground: RemSharedColor.faint, background: RemSharedColor.surface, traits: traits),
                1.5,
                "\(modeName): RemSharedColor.faint on RemSharedColor.surface must stay visible"
            )
            XCTAssertGreaterThanOrEqual(
                Self.contrastRatio(foreground: UIColor.white, background: UIColor(RemSharedColor.accent), traits: traits),
                4.5,
                "\(modeName): White label on RemSharedColor.accent must meet WCAG AA (>= 4.5)"
            )
        }

        // Native Dark Mode modal sheet elevation: `.elevated` trait level must resolve lighter
        // than `.base` so form sheets separate cleanly from underlying dark screens.
        let baseGrouped = Self.resolvedRGBA(RemColor.groupedBg, traits: darkBase)
        let elevatedGrouped = Self.resolvedRGBA(RemColor.groupedBg, traits: darkElevated)
        let baseGroupedLum = Self.relativeLuminance(r: baseGrouped.r, g: baseGrouped.g, b: baseGrouped.b)
        let elevatedGroupedLum = Self.relativeLuminance(r: elevatedGrouped.r, g: elevatedGrouped.g, b: elevatedGrouped.b)
        XCTAssertGreaterThan(
            elevatedGroupedLum,
            baseGroupedLum + 0.005,
            "Dark mode elevated groupedBg must be lighter than base groupedBg for native modal sheet elevation"
        )

        let baseSurface = Self.resolvedRGBA(RemColor.surface, traits: darkBase)
        let elevatedSurface = Self.resolvedRGBA(RemColor.surface, traits: darkElevated)
        let baseSurfaceLum = Self.relativeLuminance(r: baseSurface.r, g: baseSurface.g, b: baseSurface.b)
        let elevatedSurfaceLum = Self.relativeLuminance(r: elevatedSurface.r, g: elevatedSurface.g, b: elevatedSurface.b)
        XCTAssertGreaterThan(
            elevatedSurfaceLum,
            baseSurfaceLum + 0.005,
            "Dark mode elevated surface must be lighter than base surface for native modal sheet elevation"
        )

        // Light vs dark background polarity check.
        let lightBg = Self.resolvedRGBA(RemColor.bg, traits: lightBase)
        let darkBg = Self.resolvedRGBA(RemColor.bg, traits: darkBase)
        XCTAssertGreaterThan(
            Self.relativeLuminance(r: lightBg.r, g: lightBg.g, b: lightBg.b),
            Self.relativeLuminance(r: darkBg.r, g: darkBg.g, b: darkBg.b) + 0.5
        )
    }

    func testCardTextSizeAndAppearanceCrossPlatformContracts() {
        XCTAssertEqual(CardTextSize.allCases.map(\.shortLabel), ["S", "M", "L"])
        XCTAssertEqual(CardTextSize.allCases.map(\.menuLabel), ["Small", "Medium", "Large"])
        XCTAssertLessThan(CardTextSize.compact.questionSize, CardTextSize.default.questionSize)
        XCTAssertLessThan(CardTextSize.default.questionSize, CardTextSize.large.questionSize)
        XCTAssertLessThan(CardTextSize.compact.answerSize, CardTextSize.default.answerSize)
        XCTAssertLessThan(CardTextSize.default.answerSize, CardTextSize.large.answerSize)

        XCTAssertEqual(AppAppearance.allCases.map(\.label), ["System", "Light", "Dark"])
        XCTAssertNil(AppAppearance.system.colorScheme)
        XCTAssertEqual(AppAppearance.light.colorScheme, .light)
        XCTAssertEqual(AppAppearance.dark.colorScheme, .dark)
    }

    // MARK: - 2. Extended iPad 13" Landscape & Split View / Slide Over Matrix

    private var isExportingScreenshots: Bool {
        guard let dirPath = ProcessInfo.processInfo.environment["REM_RENDER_SCREENSHOT_DIR"] else {
            return false
        }
        return !dirPath.isEmpty
    }

    @MainActor
    private func assertExtendedIPadLayoutInvariants(for viewport: SweepViewport) async throws {
        let (_, store) = try makeTempStore()
        let now = RemStore.nowMs()

        let rustDeck = try await store.createDeck(name: "Systems::Rust", color: "#5a47e8", nowMs: now - 300)
        let cardioDeck = try await store.createDeck(name: "Medicine::Cardiology", color: "#dc2a2f", nowMs: now - 250)
        _ = try await store.createCard(
            deckId: rustDeck.id,
            front: "What does `Pin<P>` guarantee in Rust?",
            back: "The pointee cannot move in memory unless it implements `Unpin`.",
            tags: ["rust", "async"],
            nowMs: now - 200
        )
        _ = try await store.createCard(
            deckId: rustDeck.id,
            front: "How does `Send` differ from `Sync`?",
            back: "`Send` allows transferring ownership across threads; `Sync` allows sharing `&T` across threads.",
            tags: ["rust", "concurrency"],
            nowMs: now - 150
        )
        _ = try await store.createCard(
            deckId: cardioDeck.id,
            front: "What is the primary pacemaker of the heart?",
            back: "The sinoatrial (SA) node.",
            tags: ["cardiology"],
            nowMs: now - 100
        )

        // Record one review so StatsView renders populated metrics & charts.
        let session = try await store.startStudy(deckId: cardioDeck.id, nowMs: now - 50)
        _ = try session.reveal(nowMs: now - 40)
        _ = try session.grade(grade: .good, nowMs: now - 30)

        let appState = AppState(store: store)
        appState.hasDismissedOnboarding = true
        appState.collapsedDeckPaths = []
        await appState.refreshAll()
        appState.selectedTab = .today
        appState.activeDeckId = rustDeck.id

        let exportScale: CGFloat = 1.0

        // 1. RootTabView (light & dark): 4 static tabs, no overflow, no clipping.
        let rootLight = try await hostAndInspect(
            RootTabView(appState: appState),
            viewport: viewport,
            interfaceStyle: .light,
            settleMs: 120,
            renderScale: exportScale
        ) { controller, rootView, _ in
            self.assertNoHorizontalClipping(in: rootView, viewport: viewport, context: "RootTabView")
            let tabControllers = self.allViewControllers(from: controller).compactMap { $0 as? UITabBarController }
            for tabController in tabControllers {
                XCTAssertEqual(
                    tabController.tabs.count,
                    4,
                    "\(viewport.name): RootTabView must strictly expose 4 static tabs"
                )
                let items = tabController.tabBar.items ?? []
                XCTAssertLessThanOrEqual(items.count, 4, "\(viewport.name): UITabBar must not overflow")
                XCTAssertFalse(
                    items.contains { ($0.title ?? "").localizedCaseInsensitiveContains("More") },
                    "\(viewport.name): UITabBar must never show a More tab"
                )
            }
        }
        let rootDark = try await hostAndInspect(
            RootTabView(appState: appState),
            viewport: viewport,
            interfaceStyle: .dark,
            settleMs: 100
        )
        let rootLightLum = try inspectImageNonEmpty(rootLight, expectedSize: viewport.size, label: "RootTabView(\(viewport.name),light)")
        let rootDarkLum = try inspectImageNonEmpty(rootDark, expectedSize: viewport.size, label: "RootTabView(\(viewport.name),dark)")
        XCTAssertGreaterThan(rootLightLum, rootDarkLum + 30, "\(viewport.name): RootTabView light/dark separation")
        exportScreenshotIfConfigured(rootLight, filename: "sweep-root-\(viewport.name)-light.png")

        // 2. DecksView (master-detail on iPad regular, stack on Split View / Slide Over compact).
        let decksLight = try await hostAndInspect(
            DecksView(appState: appState),
            viewport: viewport,
            interfaceStyle: .light,
            settleMs: 120,
            renderScale: exportScale
        ) { _, rootView, _ in
            self.assertNoHorizontalClipping(in: rootView, viewport: viewport, context: "DecksView")
        }
        let decksDark = try await hostAndInspect(
            DecksView(appState: appState),
            viewport: viewport,
            interfaceStyle: .dark,
            settleMs: 100
        )
        let decksLightLum = try inspectImageNonEmpty(decksLight, expectedSize: viewport.size, label: "DecksView(\(viewport.name),light)")
        let decksDarkLum = try inspectImageNonEmpty(decksDark, expectedSize: viewport.size, label: "DecksView(\(viewport.name),dark)")
        XCTAssertGreaterThan(decksLightLum, decksDarkLum + 30, "\(viewport.name): DecksView light/dark separation")
        exportScreenshotIfConfigured(decksLight, filename: "sweep-decks-\(viewport.name)-light.png")

        // 3. DeckDetailView.
        let detailLight = try await hostAndInspect(
            NavigationStack { DeckDetailView(appState: appState, deckId: rustDeck.id) },
            viewport: viewport,
            interfaceStyle: .light,
            settleMs: 120
        ) { _, rootView, _ in
            self.assertNoHorizontalClipping(in: rootView, viewport: viewport, context: "DeckDetailView")
        }
        let detailDark = try await hostAndInspect(
            NavigationStack { DeckDetailView(appState: appState, deckId: rustDeck.id) },
            viewport: viewport,
            interfaceStyle: .dark,
            settleMs: 100
        )
        let detailLightLum = try inspectImageNonEmpty(detailLight, expectedSize: viewport.size, label: "DeckDetailView(\(viewport.name),light)")
        let detailDarkLum = try inspectImageNonEmpty(detailDark, expectedSize: viewport.size, label: "DeckDetailView(\(viewport.name),dark)")
        XCTAssertGreaterThan(detailLightLum, detailDarkLum + 30)

        // 4. SearchView: assert readable-measure alignment on iPad 13" landscape (no 1,366pt full-bleed bar).
        appState.globalSearchText = "Rust"
        let searchLight = try await hostAndInspect(
            SearchView(appState: appState),
            viewport: viewport,
            interfaceStyle: .light,
            settleMs: 120,
            renderScale: exportScale
        ) { _, rootView, _ in
            self.assertNoHorizontalClipping(in: rootView, viewport: viewport, context: "SearchView")
            if viewport.name == SweepViewport.ipad13Landscape.name {
                let searchBars = self.visibleSubviews(in: rootView).compactMap { $0 as? UISearchBar }
                for bar in searchBars {
                    let barFrame = bar.convert(bar.bounds, to: rootView)
                    guard barFrame.width > 10 else { continue }
                    XCTAssertLessThanOrEqual(
                        barFrame.width,
                        RemLayout.contentMeasure + 80.0,
                        "SearchView(\(viewport.name)): UISearchBar stretched to \(barFrame.width)pt (expected readable measure <= \(RemLayout.contentMeasure + 80.0)pt)"
                    )
                }
            }
        }
        let searchDark = try await hostAndInspect(
            SearchView(appState: appState),
            viewport: viewport,
            interfaceStyle: .dark,
            settleMs: 100
        )
        let searchLightLum = try inspectImageNonEmpty(searchLight, expectedSize: viewport.size, label: "SearchView(\(viewport.name),light)")
        let searchDarkLum = try inspectImageNonEmpty(searchDark, expectedSize: viewport.size, label: "SearchView(\(viewport.name),dark)")
        XCTAssertGreaterThan(searchLightLum, searchDarkLum + 30)
        exportScreenshotIfConfigured(searchLight, filename: "sweep-search-\(viewport.name)-light.png")
        appState.globalSearchText = ""

        // 5. TodayView, SettingsView, StatsView.
        for (label, viewBuilder) in [
            ("TodayView", AnyView(TodayView(appState: appState))),
            ("SettingsView", AnyView(SettingsView(appState: appState, showsDoneButton: true))),
            ("StatsView", AnyView(StatsView(appState: appState))),
        ] {
            let lightImg = try await hostAndInspect(
                viewBuilder,
                viewport: viewport,
                interfaceStyle: .light,
                settleMs: 120
            ) { _, rootView, _ in
                self.assertNoHorizontalClipping(in: rootView, viewport: viewport, context: label)
            }
            let darkImg = try await hostAndInspect(
                viewBuilder,
                viewport: viewport,
                interfaceStyle: .dark,
                settleMs: 100
            )
            let lightLum = try inspectImageNonEmpty(lightImg, expectedSize: viewport.size, label: "\(label)(\(viewport.name),light)")
            let darkLum = try inspectImageNonEmpty(darkImg, expectedSize: viewport.size, label: "\(label)(\(viewport.name),dark)")
            XCTAssertGreaterThan(lightLum, darkLum + 30, "\(label)(\(viewport.name)): light/dark luminance delta")
        }
    }

    @MainActor
    func testIPad13LandscapeLayoutInvariants() async throws {
        try await assertExtendedIPadLayoutInvariants(for: .ipad13Landscape)
    }

    @MainActor
    func testIPadSplitHalfLayoutInvariants() async throws {
        try await assertExtendedIPadLayoutInvariants(for: .ipadSplitHalf)
    }

    @MainActor
    func testIPadSlideOverLayoutInvariants() async throws {
        try await assertExtendedIPadLayoutInvariants(for: .ipadSlideOver)
    }

    // MARK: - 3. Dynamic Type (.accessibilityExtraLarge) Layout Invariants

    @MainActor
    private func assertDynamicTypeAccessibilityExtraLargeNoClippingOrOverlap(
        for viewport: SweepViewport
    ) async throws {
        let (_, store) = try makeTempStore()
        let now = RemStore.nowMs()

        let deck = try await store.createDeck(name: "Distributed Systems::Consensus", color: "#5a47e8", nowMs: now - 200)
        _ = try await store.createCard(
            deckId: deck.id,
            front: "Why does Raft require a leader's log to be at least as up-to-date as a majority quorum?",
            back: "So committed log entries are guaranteed to survive every future leader election.",
            tags: ["raft", "consensus", "systems"],
            nowMs: now - 100
        )

        let appState = AppState(store: store)
        appState.hasDismissedOnboarding = true
        appState.collapsedDeckPaths = []
        await appState.refreshAll()

        let screens: [(String, AnyView)] = [
            ("TodayView", AnyView(TodayView(appState: appState))),
            ("DecksView", AnyView(DecksView(appState: appState))),
            ("DeckDetailView", AnyView(NavigationStack { DeckDetailView(appState: appState, deckId: deck.id) })),
            ("QuickCaptureSheet", AnyView(QuickCaptureSheet(appState: appState, initialDeckId: deck.id, editingCard: nil, onSaved: nil))),
            ("SettingsView", AnyView(SettingsView(appState: appState, showsDoneButton: true))),
            ("PremiumPaywallSheet", AnyView(PremiumPaywallSheet(appState: appState))),
        ]

        for (name, view) in screens {
            let image = try await hostAndInspect(
                view,
                viewport: viewport,
                interfaceStyle: .light,
                contentSizeCategory: .accessibilityExtraLarge,
                dynamicTypeSize: .accessibility2,
                settleMs: 120
            ) { _, rootView, _ in
                self.assertNoHorizontalClipping(
                    in: rootView,
                    viewport: viewport,
                    context: "DynamicType-AXL.\(name)"
                )
            }
            _ = try inspectImageNonEmpty(
                image,
                expectedSize: viewport.size,
                label: "DynamicType-AXL.\(name)(\(viewport.name))"
            )
        }

        // ReviewScreen under Accessibility Extra Large: verify zero clipping and non-overlapping header vs dock.
        let exportScale: CGFloat = 1.0
        let reviewImg = try await hostAndInspect(
            ReviewScreen(appState: appState, deckId: deck.id),
            viewport: viewport,
            interfaceStyle: .light,
            contentSizeCategory: .accessibilityExtraLarge,
            dynamicTypeSize: .accessibility2,
            settleMs: 180,
            renderScale: exportScale
        ) { _, rootView, _ in
            self.assertNoHorizontalClipping(
                in: rootView,
                viewport: viewport,
                context: "DynamicType-AXL.ReviewScreen"
            )
            let views = self.visibleSubviews(in: rootView)
            if let navBar = views.compactMap({ $0 as? UINavigationBar }).first {
                let navFrame = navBar.convert(navBar.bounds, to: rootView)
                let bottomButtons = views
                    .compactMap { $0 as? UIButton }
                    .map { $0.convert($0.bounds, to: rootView) }
                    .filter { $0.minY > viewport.size.height * 0.5 && $0.height >= 36 }
                for btnFrame in bottomButtons {
                    XCTAssertGreaterThanOrEqual(
                        btnFrame.minY,
                        navFrame.maxY,
                        "DynamicType-AXL.ReviewScreen(\(viewport.name)): bottom dock button overlapped nav bar"
                    )
                    XCTAssertLessThanOrEqual(
                        btnFrame.maxY,
                        viewport.size.height + 2.0,
                        "DynamicType-AXL.ReviewScreen(\(viewport.name)): bottom dock button clipped below viewport"
                    )
                }
            }
        }
        _ = try inspectImageNonEmpty(
            reviewImg,
            expectedSize: viewport.size,
            label: "DynamicType-AXL.ReviewScreen(\(viewport.name))"
        )
        exportScreenshotIfConfigured(reviewImg, filename: "sweep-axl-review-\(viewport.name).png")
    }

    @MainActor
    func testDynamicTypeAccessibilityExtraLargeCompactIPhoneNoClippingOrOverlap() async throws {
        try await assertDynamicTypeAccessibilityExtraLargeNoClippingOrOverlap(for: .iphone)
    }

    @MainActor
    func testDynamicTypeAccessibilityExtraLargeRegularIPadNoClippingOrOverlap() async throws {
        try await assertDynamicTypeAccessibilityExtraLargeNoClippingOrOverlap(for: .ipadPortrait)
    }

    // MARK: - 4. Shared Extension & Widget Surface Render Smoke Checks

    @MainActor
    func testRemSharedExtensionComponentsRenderInLightAndDarkModes() async throws {
        let snapshot = WidgetSnapshot(
            generatedAtMs: RemStore.nowMs(),
            calendarDay: "2026-12-02",
            totalDue: 24,
            newDue: 6,
            reviewDue: 18,
            estimatedMinutes: 5,
            reviewedToday: 12,
            recallTodayPercent: 92,
            currentStreakDays: 7,
            totalDecks: 3,
            topDecks: [
                WidgetDeckSummary(id: "d1", name: "Systems::Rust", color: "#5a47e8", icon: "🦀", dueCount: 14, newDueCount: 4, totalCards: 60),
                WidgetDeckSummary(id: "d2", name: "Medicine::Cardiology", color: "#dc2a2f", icon: nil, dueCount: 10, newDueCount: 2, totalCards: 45),
            ]
        )

        let sizes: [(String, CGSize)] = [
            ("widget-small", CGSize(width: 170, height: 170)),
            ("widget-medium", CGSize(width: 364, height: 170)),
        ]

        for (label, size) in sizes {
            let widgetSurface = VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    RemSharedLogoMark(size: 18, isAccented: false)
                    Text("rem")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RemSharedColor.muted)
                    Spacer()
                    RemSharedLogoMark(size: 18, isAccented: true)
                }
                Text("\(snapshot.totalDue) due")
                    .font(.title2.weight(.bold).monospacedDigit())
                    .foregroundStyle(RemSharedColor.text)
                Text("\(snapshot.currentStreakDays)d streak · \(snapshot.reviewedToday) reviewed")
                    .font(.caption)
                    .foregroundStyle(RemSharedColor.muted)
                    .lineLimit(1)
                if size.width >= 300 {
                    ForEach(snapshot.topDecks.prefix(2), id: \.id) { deck in
                        HStack {
                            DeckIconView(
                                icon: deck.icon,
                                size: 12,
                                slotWidth: 16,
                                fallbackColor: RemSharedColor.muted
                            )
                            Text(deck.name)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(RemSharedColor.text)
                                .lineLimit(1)
                            Spacer()
                            Text("\(deck.dueCount)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(RemSharedColor.accent)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(RemSharedColor.surface)

            let renderedLight = await renderImageWithRetry(
                widgetSurface.environment(\.colorScheme, .light),
                size: size,
                scale: 2.0
            )
            let renderedDark = await renderImageWithRetry(
                widgetSurface.environment(\.colorScheme, .dark),
                size: size,
                scale: 2.0
            )
            let lightImg = try XCTUnwrap(renderedLight, "\(label): light ImageRenderer returned nil")
            let darkImg = try XCTUnwrap(renderedDark, "\(label): dark ImageRenderer returned nil")
            let lightLum = try inspectImageNonEmpty(lightImg, expectedSize: size, label: "\(label)(light)")
            let darkLum = try inspectImageNonEmpty(darkImg, expectedSize: size, label: "\(label)(dark)")
            XCTAssertGreaterThan(lightLum, darkLum + 35, "\(label): expected clear light/dark separation")
        }
    }

    @MainActor
    func testCompactDeckDetailStudyButtonSizingAndAlignment() async throws {
        let (_, store) = try makeTempStore()
        let now = RemStore.nowMs()

        let systems = try await store.createDeck(name: "Systems", color: "#5a47e8", nowMs: now - 300)
        let distributed = try await store.createDeck(name: "Systems::Distributed", color: "#5a47e8", nowMs: now - 250)
        let rust = try await store.createDeck(name: "Systems::Rust", color: "#d97914", nowMs: now - 200)
        _ = try await store.createCard(
            deckId: distributed.id,
            front: "Why does Raft require majority quorums?",
            back: "Any two majorities intersect so committed entries survive leader changes.",
            tags: ["raft"],
            nowMs: now - 150
        )
        _ = try await store.createCard(
            deckId: rust.id,
            front: "What does Send mean in Rust?",
            back: "Ownership of the value can safely transfer across threads.",
            tags: ["rust"],
            nowMs: now - 100
        )

        let appState = AppState(store: store)
        appState.hasDismissedOnboarding = true
        appState.collapsedDeckPaths = []
        await appState.refreshAll()

        let content = NavigationStack {
            DeckDetailView(appState: appState, deckId: systems.id)
        }

        var inspectedCardFrame: CGRect?
        let lightImg = try await hostAndInspect(
            content,
            viewport: .iphone,
            interfaceStyle: .light,
            settleMs: 180,
            renderScale: 2.0
        ) { _, rootView, _ in
            self.assertNoHorizontalClipping(in: rootView, viewport: .iphone, context: "DeckDetailView(iphone)")
            let views = self.visibleSubviews(in: rootView)
            if let collectionView = views.compactMap({ $0 as? UICollectionView }).first,
               let subdeckCell = collectionView.cellForItem(at: IndexPath(item: 0, section: 1)) {
                inspectedCardFrame = subdeckCell.convert(subdeckCell.bounds, to: rootView)
            }
        }
        let darkImg = try await hostAndInspect(
            content,
            viewport: .iphone,
            interfaceStyle: .dark,
            settleMs: 140,
            renderScale: 2.0
        )

        let lightLum = try inspectImageNonEmpty(lightImg, expectedSize: SweepViewport.iphone.size, label: "DeckDetailView(iphone,light)")
        let darkLum = try inspectImageNonEmpty(darkImg, expectedSize: SweepViewport.iphone.size, label: "DeckDetailView(iphone,dark)")
        XCTAssertGreaterThan(lightLum, darkLum + 30)
        exportScreenshotIfConfigured(lightImg, filename: "sweep-deck-detail-iphone-light.png")
        exportScreenshotIfConfigured(darkImg, filename: "sweep-deck-detail-iphone-dark.png")

        // Measure the rendered brand-indigo Study CTA bounds in the header band (above the Subdecks card).
        let cardFrame = try XCTUnwrap(inspectedCardFrame, "Expected Subdecks card cell in compact DeckDetailView")
        let cgImage = try XCTUnwrap(lightImg.cgImage, "Expected CGImage for compact DeckDetailView")
        let imgW = cgImage.width
        let imgH = cgImage.height
        var rgba = [UInt8](repeating: 0, count: imgW * imgH * 4)
        let ctx = try XCTUnwrap(
            CGContext(
                data: &rgba,
                width: imgW,
                height: imgH,
                bitsPerComponent: 8,
                bytesPerRow: imgW * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: imgW, height: imgH))

        let scale = CGFloat(imgW) / SweepViewport.iphone.size.width
        let maxSearchY = min(imgH, Int(floor(cardFrame.minY * scale)))
        var minX = imgW, maxX = 0, minY = imgH, maxY = 0
        for y in 0..<maxSearchY {
            for x in 0..<imgW {
                let offset = (y * imgW + x) * 4
                let r = Int(rgba[offset])
                let g = Int(rgba[offset + 1])
                let b = Int(rgba[offset + 2])
                // Prominent brand indigo fill (#5A47E8 / glassProminent tinted indigo)
                if b > 190 && r > 55 && r < 145 && g < 120 {
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                    minY = min(minY, y)
                    maxY = max(maxY, y)
                }
            }
        }
        XCTAssertLessThan(minX, maxX, "Expected prominent Study button rendered above Subdecks card")
        let studyBounds = CGRect(
            x: CGFloat(minX) / scale,
            y: CGFloat(minY) / scale,
            width: CGFloat(maxX - minX + 1) / scale,
            height: CGFloat(maxY - minY + 1) / scale
        )
        XCTAssertGreaterThanOrEqual(
            studyBounds.height,
            44.0,
            "Compact Study button must meet Apple HIG >= 44pt height (.controlSize(.large)); got \(studyBounds.height)pt"
        )
        XCTAssertEqual(
            studyBounds.minX,
            cardFrame.minX,
            accuracy: 2.0,
            "Compact Study button leading edge (\(studyBounds.minX)) should align flush with grouped cards (\(cardFrame.minX))"
        )
        XCTAssertEqual(
            studyBounds.maxX,
            cardFrame.maxX,
            accuracy: 2.0,
            "Compact Study button trailing edge (\(studyBounds.maxX)) should align flush with grouped cards (\(cardFrame.maxX))"
        )
    }

    func testCrossDeviceDeckDisplayPathFormattingConsistency() {
        XCTAssertEqual(DeckTreeBuilder.displayPath("Systems::Distributed"), "Systems / Distributed")
        XCTAssertEqual(DeckTreeBuilder.displayPath("Anatomy::Unit 01::Cells"), "Anatomy / Unit 01 / Cells")
        XCTAssertEqual(DeckTreeBuilder.displayPath("Japanese"), "Japanese")
        XCTAssertEqual(
            RemAppGroup.formatDeckDisplayPath("Systems::Distributed"),
            DeckTreeBuilder.displayPath("Systems::Distributed")
        )
        XCTAssertEqual(
            RemAppGroup.formatDeckDisplayPath("Medicine::Cardiology"),
            "Medicine / Cardiology"
        )
    }
}
