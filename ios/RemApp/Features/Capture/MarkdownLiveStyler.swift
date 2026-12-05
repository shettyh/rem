import SwiftUI
import UIKit

// MARK: - Cached Trait-Aware Editor Theme

/// Immutable, trait-resolved typography & color palette for `RemMarkdownTextStorage`.
/// Rebuilt only when the base font or `UITraitCollection` (Dark/Light, High Contrast,
/// Dynamic Type) actually changes — zero per-keystroke allocations.
struct MarkdownEditorTheme {
    struct Key: Equatable {
        let basePointSize: CGFloat
        let baseWeightRaw: CGFloat
        let userInterfaceStyle: UIUserInterfaceStyle
        let contentSizeCategory: UIContentSizeCategory
        let accessibilityContrast: UIAccessibilityContrast
        let userInterfaceLevel: UIUserInterfaceLevel
    }

    let key: Key

    // Fonts
    let bodyFont: UIFont
    let boldFont: UIFont
    let italicFont: UIFont
    let boldItalicFont: UIFont
    let h1Font: UIFont
    let h2Font: UIFont
    let h3Font: UIFont
    let codeFont: UIFont
    let codeBoldFont: UIFont
    let mathFont: UIFont
    let markerFont: UIFont
    let compactTokenFont: UIFont
    let rubyReadingFont: UIFont
    let hiddenSyntaxFont: UIFont

    // Colors
    let textColor: UIColor
    let mutedColor: UIColor
    let syntaxColor: UIColor
    let accentColor: UIColor
    let accentTextColor: UIColor
    let clozeBgColor: UIColor
    let codeBgColor: UIColor
    let codeBlockBgColor: UIColor
    let mathBgColor: UIColor
    let codeKeywordColor: UIColor
    let codeStringColor: UIColor
    let codeNumberColor: UIColor
    let codeCommentColor: UIColor

    // Paragraph Styles
    let bodyParagraphStyle: NSParagraphStyle
    let headingParagraphStyle: NSParagraphStyle
    let listParagraphStyle: NSParagraphStyle
    let quoteParagraphStyle: NSParagraphStyle
    let codeBlockParagraphStyle: NSParagraphStyle

    // Prebuilt attribute bundles for fast O(1) reset, `typingAttributes`, and syntax reveal/hide
    let baseAttributes: [NSAttributedString.Key: Any]
    let visibleSyntaxAttributes: [NSAttributedString.Key: Any]
    let hiddenSyntaxAttributes: [NSAttributedString.Key: Any]

    init(
        basePointSize: CGFloat,
        baseWeight: UIFont.Weight,
        traitCollection: UITraitCollection
    ) {
        self.key = Key(
            basePointSize: basePointSize,
            baseWeightRaw: baseWeight.rawValue,
            userInterfaceStyle: traitCollection.userInterfaceStyle,
            contentSizeCategory: traitCollection.preferredContentSizeCategory,
            accessibilityContrast: traitCollection.accessibilityContrast,
            userInterfaceLevel: traitCollection.userInterfaceLevel
        )

        let metrics = UIFontMetrics(forTextStyle: .body)
        let rawBody = UIFont.systemFont(ofSize: basePointSize, weight: baseWeight)
        let scaledBody = metrics.scaledFont(for: rawBody, compatibleWith: traitCollection)
        let scaledSize = scaledBody.pointSize

        self.bodyFont = scaledBody
        self.boldFont = Self.font(size: scaledSize, weight: baseWeight == .semibold ? .heavy : .bold, italic: false)
        self.italicFont = Self.font(size: scaledSize, weight: baseWeight, italic: true)
        self.boldItalicFont = Self.font(size: scaledSize, weight: baseWeight == .semibold ? .heavy : .bold, italic: true)

        self.h1Font = UIFont.systemFont(ofSize: round(scaledSize * 1.28), weight: .bold)
        self.h2Font = UIFont.systemFont(ofSize: round(scaledSize * 1.15), weight: .bold)
        self.h3Font = UIFont.systemFont(ofSize: round(scaledSize * 1.06), weight: .semibold)

        let codeSize = max(12, round(scaledSize * 0.87))
        self.codeFont = UIFont.monospacedSystemFont(ofSize: codeSize, weight: .regular)
        self.codeBoldFont = UIFont.monospacedSystemFont(ofSize: codeSize, weight: .semibold)

        if let serifDesc = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .body)
            .withDesign(.serif)?
            .withSymbolicTraits(.traitItalic)
        {
            self.mathFont = UIFont(descriptor: serifDesc, size: scaledSize)
        } else {
            self.mathFont = UIFont.italicSystemFont(ofSize: scaledSize)
        }

        self.markerFont = UIFont.monospacedSystemFont(ofSize: max(10.5, round(scaledSize * 0.76)), weight: .regular)
        self.compactTokenFont = UIFont.monospacedSystemFont(ofSize: max(10.5, round(scaledSize * 0.72)), weight: .medium)
        self.rubyReadingFont = UIFont.systemFont(ofSize: max(11, round(scaledSize * 0.76)), weight: .regular)
        self.hiddenSyntaxFont = UIFont.systemFont(ofSize: 0.01)

        let isDark = traitCollection.userInterfaceStyle == .dark
        let isHighContrast = traitCollection.accessibilityContrast == .high

        self.textColor = UIColor(RemColor.text).resolvedColor(with: traitCollection)
        self.mutedColor = UIColor(RemColor.muted).resolvedColor(with: traitCollection)
        let rawFaint = UIColor(RemColor.faint).resolvedColor(with: traitCollection)
        self.syntaxColor = isHighContrast ? self.mutedColor : rawFaint.withAlphaComponent(isDark ? 0.78 : 0.72)
        self.accentColor = UIColor(RemColor.accent).resolvedColor(with: traitCollection)
        self.accentTextColor = UIColor(RemColor.searchHighlightText).resolvedColor(with: traitCollection)
        self.clozeBgColor = UIColor(RemColor.accentTint).resolvedColor(with: traitCollection)
        self.codeBgColor = isDark
            ? UIColor(white: 1.0, alpha: isHighContrast ? 0.14 : 0.09)
            : UIColor(white: 0.0, alpha: isHighContrast ? 0.09 : 0.055)
        self.codeBlockBgColor = isDark
            ? UIColor(white: 1.0, alpha: isHighContrast ? 0.11 : 0.065)
            : UIColor(white: 0.0, alpha: isHighContrast ? 0.075 : 0.04)
        self.mathBgColor = self.accentColor.withAlphaComponent(isDark ? 0.14 : 0.07)

        self.codeKeywordColor = isDark ? UIColor(hex: 0xFF7B72) : UIColor(hex: 0xB42318)
        self.codeStringColor = isDark ? UIColor(hex: 0xA5D6FF) : UIColor(hex: 0x175CD3)
        self.codeNumberColor = isDark ? UIColor(hex: 0x79C0FF) : UIColor(hex: 0x026AA2)
        self.codeCommentColor = self.mutedColor

        let bodyStyle = NSMutableParagraphStyle()
        bodyStyle.lineSpacing = 4.5
        bodyStyle.paragraphSpacing = 3
        self.bodyParagraphStyle = bodyStyle

        let headingStyle = NSMutableParagraphStyle()
        headingStyle.lineSpacing = 3
        headingStyle.paragraphSpacingBefore = 4
        headingStyle.paragraphSpacing = 4
        self.headingParagraphStyle = headingStyle

        let listStyle = NSMutableParagraphStyle()
        listStyle.lineSpacing = 4
        listStyle.paragraphSpacing = 2.5
        listStyle.firstLineHeadIndent = 4
        listStyle.headIndent = 20
        self.listParagraphStyle = listStyle

        let quoteStyle = NSMutableParagraphStyle()
        quoteStyle.lineSpacing = 4
        quoteStyle.paragraphSpacing = 3
        quoteStyle.firstLineHeadIndent = 14
        quoteStyle.headIndent = 14
        self.quoteParagraphStyle = quoteStyle

        let codeStyle = NSMutableParagraphStyle()
        codeStyle.lineSpacing = 3
        codeStyle.paragraphSpacing = 1
        codeStyle.firstLineHeadIndent = 10
        codeStyle.headIndent = 10
        self.codeBlockParagraphStyle = codeStyle

        self.baseAttributes = [
            .font: scaledBody,
            .foregroundColor: self.textColor,
            .paragraphStyle: bodyStyle,
        ]
        self.visibleSyntaxAttributes = [
            .font: self.markerFont,
            .foregroundColor: self.syntaxColor,
        ]
        self.hiddenSyntaxAttributes = [
            .font: self.hiddenSyntaxFont,
            .foregroundColor: UIColor.clear,
        ]
    }

    private static func font(size: CGFloat, weight: UIFont.Weight, italic: Bool) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard italic else { return base }
        if let desc = base.fontDescriptor.withSymbolicTraits([base.fontDescriptor.symbolicTraits, .traitItalic]) {
            return UIFont(descriptor: desc, size: size)
        }
        return UIFont.italicSystemFont(ofSize: size)
    }
}

// MARK: - Single-Pass Incremental Live Markdown Styler

/// Zero-regex, UTF-16 single-pass Markdown, Cloze, Math, Furigana, Code, and Asset styler.
/// Operates incrementally on the dirty paragraph range (expanding only when fenced code blocks
/// are touched) so typing stays sub-millisecond even in long study cards.
enum MarkdownLiveStyler {
    private static let codeKeywords: Set<String> = [
        "fn", "let", "mut", "pub", "struct", "enum", "impl", "trait", "for", "in",
        "match", "if", "else", "while", "loop", "return", "async", "await", "use",
        "const", "static", "type", "self", "true", "false", "func", "var", "class",
        "actor", "protocol", "extension", "guard", "switch", "case", "default",
        "import", "throws", "try", "catch", "final", "private", "public", "nil",
        "function", "export", "from", "interface", "extends", "new", "null", "def",
        "None", "True", "False", "SELECT", "FROM", "WHERE", "INSERT", "UPDATE", "DELETE",
    ]

    /// Computes the minimal UTF-16 range that needs re-styling after an edit at `editedRange`.
    /// Normally this is just the enclosing paragraph(s); if a code fence delimiter (` ``` ` or `~~~`)
    /// is present or edited, expands cleanly to cover the fence tail so fence parity stays exact.
    static func dirtyRange(for editedRange: NSRange, in text: NSString) -> NSRange {
        let len = text.length
        guard len > 0 else { return NSRange(location: 0, length: 0) }
        let safeLoc = max(0, min(editedRange.location, len))
        let safeLen = max(0, min(editedRange.length, len - safeLoc))
        var range = text.paragraphRange(for: NSRange(location: safeLoc, length: safeLen))

        // If the document contains fenced code blocks and the edited paragraph touches a fence
        // marker (or could close/open one), restyle from the paragraph start through the end
        // so fence state stays consistent without ever scanning backwards unnecessarily.
        if text.contains("```") || text.contains("~~~") {
            let chunk = text.substring(with: range)
            if chunk.contains("``") || chunk.contains("~~") {
                range = NSRange(location: range.location, length: len - range.location)
            }
        }
        return range
    }

    /// Styles `targetRange` directly in `storage` (assumed to be inside `beginEditing()`/`endEditing()`
    /// or `NSTextStorage.processEditing()`). Returns the exact range whose attributes were updated.
    ///
    /// Bear 2–style caret-aware syntax hiding:
    /// - Lines intersecting `activeRevealRange` display Markdown syntax markers softly dimmed.
    /// - All other lines (or the entire field when `activeRevealRange == nil`) collapse syntax
    ///   delimiters (`## `, `**`, `*`, `~~`, `` ` ``, `$`, `{{cN::`, `}}`) so the document reads
    ///   as clean WYSIWYG while preserving 100% lossless Markdown in `NSTextStorage`.
    @discardableResult
    static func styleRange(
        _ targetRange: NSRange,
        in storage: NSMutableAttributedString,
        theme: MarkdownEditorTheme,
        activeRevealRange: NSRange? = nil
    ) -> NSRange {
        let ns = storage.string as NSString
        let totalLen = ns.length
        guard totalLen > 0 else { return NSRange(location: 0, length: 0) }

        let safeLoc = max(0, min(targetRange.location, totalLen))
        let safeLen = max(0, min(targetRange.length, totalLen - safeLoc))
        let range = ns.paragraphRange(for: NSRange(location: safeLoc, length: safeLen))
        guard range.length > 0 else { return range }

        let resolvedRevealRange: NSRange?
        if let reveal = activeRevealRange {
            let rLoc = max(0, min(reveal.location, totalLen))
            let rLen = max(0, min(reveal.length, totalLen - rLoc))
            resolvedRevealRange = ns.paragraphRange(for: NSRange(location: rLoc, length: rLen))
        } else {
            resolvedRevealRange = nil
        }

        // 1. Reset base attributes across the target range in one fast pass.
        storage.setAttributes(theme.baseAttributes, range: range)

        // 2. Determine fenced code block state entering `range.location`.
        var openFence: (ch: unichar, count: Int)? = nil
        if range.location > 0 && (ns.contains("```") || ns.contains("~~~")) {
            var scan = 0
            while scan < range.location {
                let lineRange = ns.lineRange(for: NSRange(location: scan, length: 0))
                let contentRange = trimTrailingNewlines(lineRange, in: ns)
                updateFenceState(in: ns, lineRange: contentRange, openFence: &openFence)
                let next = NSMaxRange(lineRange)
                if next <= scan { break }
                scan = next
            }
        }

        // 3. Style line-by-line within `range`.
        let rangeEnd = NSMaxRange(range)
        var cursor = range.location
        while cursor < rangeEnd {
            let lineRange = ns.lineRange(for: NSRange(location: cursor, length: 0))
            let contentRange = trimTrailingNewlines(lineRange, in: ns)
            let revealLine: Bool
            if let reveal = resolvedRevealRange {
                revealLine = NSIntersectionRange(lineRange, reveal).length > 0
            } else {
                revealLine = false
            }

            if let fence = openFence {
                if isFenceCloser(in: ns, lineRange: contentRange, ch: fence.ch, minCount: fence.count) {
                    storage.addAttributes([
                        .font: theme.markerFont,
                        .foregroundColor: theme.syntaxColor,
                        .backgroundColor: theme.codeBlockBgColor,
                        .paragraphStyle: theme.codeBlockParagraphStyle,
                    ], range: lineRange)
                    openFence = nil
                } else {
                    storage.addAttributes([
                        .font: theme.codeFont,
                        .foregroundColor: theme.textColor,
                        .backgroundColor: theme.codeBlockBgColor,
                        .paragraphStyle: theme.codeBlockParagraphStyle,
                    ], range: lineRange)
                    highlightCodeLine(contentRange, in: ns, storage: storage, theme: theme)
                }
            } else if let opened = parseFenceOpener(in: ns, lineRange: contentRange) {
                openFence = (opened.ch, opened.count)
                storage.addAttributes([
                    .font: theme.markerFont,
                    .foregroundColor: theme.syntaxColor,
                    .backgroundColor: theme.codeBlockBgColor,
                    .paragraphStyle: theme.codeBlockParagraphStyle,
                ], range: lineRange)
                if opened.infoRange.length > 0 {
                    storage.addAttribute(.foregroundColor, value: theme.accentTextColor, range: opened.infoRange)
                }
            } else {
                styleRegularLine(
                    lineRange: lineRange,
                    contentRange: contentRange,
                    in: ns,
                    storage: storage,
                    theme: theme,
                    revealSyntax: revealLine
                )
            }

            let next = NSMaxRange(lineRange)
            if next <= cursor { break }
            cursor = next
        }

        return range
    }

    // MARK: - Line-Level Styling

    private static func styleRegularLine(
        lineRange: NSRange,
        contentRange: NSRange,
        in ns: NSString,
        storage: NSMutableAttributedString,
        theme: MarkdownEditorTheme,
        revealSyntax: Bool
    ) {
        guard contentRange.length > 0 else { return }

        let firstNonSpace = skipLeadingSpaces(in: ns, range: contentRange)
        guard firstNonSpace < NSMaxRange(contentRange) else { return }
        let trimmedLen = NSMaxRange(contentRange) - firstNonSpace
        let firstChar = ns.character(at: firstNonSpace)
        let markerAttrs = revealSyntax ? theme.visibleSyntaxAttributes : theme.hiddenSyntaxAttributes

        // Horizontal rule: ---, ***, ___
        if trimmedLen >= 3 && (firstChar == 45 || firstChar == 42 || firstChar == 95) { // '-', '*', '_'
            var allSame = true
            for i in firstNonSpace..<NSMaxRange(contentRange) {
                let c = ns.character(at: i)
                if c != firstChar && c != 32 && c != 9 {
                    allSame = false
                    break
                }
            }
            if allSame {
                storage.addAttributes(theme.visibleSyntaxAttributes, range: contentRange)
                return
            }
        }

        // Display math block line `$$...$$` or `$$`
        if trimmedLen >= 2 && firstChar == 36 && ns.character(at: firstNonSpace + 1) == 36 {
            let hasClosingDollars: Bool
            let last2 = NSMaxRange(contentRange) - 2
            if trimmedLen >= 4 && ns.character(at: last2) == 36 && ns.character(at: last2 + 1) == 36 {
                hasClosingDollars = true
            } else {
                hasClosingDollars = false
            }

            if revealSyntax {
                storage.addAttributes([
                    .font: theme.mathFont,
                    .backgroundColor: theme.mathBgColor,
                ], range: contentRange)
                storage.addAttributes(theme.visibleSyntaxAttributes, range: NSRange(location: firstNonSpace, length: 2))
                if hasClosingDollars {
                    storage.addAttributes(theme.visibleSyntaxAttributes, range: NSRange(location: last2, length: 2))
                }
            } else {
                storage.addAttributes(theme.hiddenSyntaxAttributes, range: NSRange(location: firstNonSpace, length: 2))
                let innerStart = firstNonSpace + 2
                let innerEnd = hasClosingDollars ? last2 : NSMaxRange(contentRange)
                if innerEnd > innerStart {
                    storage.addAttributes([
                        .font: theme.mathFont,
                        .backgroundColor: theme.mathBgColor,
                    ], range: NSRange(location: innerStart, length: innerEnd - innerStart))
                }
                if hasClosingDollars {
                    storage.addAttributes(theme.hiddenSyntaxAttributes, range: NSRange(location: last2, length: 2))
                }
            }
            return
        }

        // ATX Heading: `# `, `## `, `### `
        if firstChar == 35 { // '#'
            var hashes = 0
            var scan = firstNonSpace
            let end = NSMaxRange(contentRange)
            while scan < end && ns.character(at: scan) == 35 && hashes < 6 {
                hashes += 1
                scan += 1
            }
            if hashes >= 1 && scan < end && ns.character(at: scan) == 32 {
                let headingFont: UIFont = hashes == 1 ? theme.h1Font : (hashes == 2 ? theme.h2Font : theme.h3Font)
                storage.addAttributes([
                    .font: headingFont,
                    .paragraphStyle: theme.headingParagraphStyle,
                ], range: lineRange)
                let markerRange = NSRange(location: firstNonSpace, length: hashes + 1)
                storage.addAttributes(markerAttrs, range: markerRange)
                let bodyStart = NSMaxRange(markerRange)
                if bodyStart < end {
                    styleInline(
                        range: NSRange(location: bodyStart, length: end - bodyStart),
                        in: ns,
                        storage: storage,
                        theme: theme,
                        defaultFont: headingFont,
                        isBoldContext: true,
                        revealSyntax: revealSyntax
                    )
                }
                return
            }
        }

        // Blockquote: `> ` (structural marker stays visible)
        if firstChar == 62 { // '>'
            let end = NSMaxRange(contentRange)
            let markerLen = (firstNonSpace + 1 < end && ns.character(at: firstNonSpace + 1) == 32) ? 2 : 1
            storage.addAttributes([
                .paragraphStyle: theme.quoteParagraphStyle,
                .foregroundColor: theme.mutedColor,
                .font: theme.italicFont,
            ], range: lineRange)
            storage.addAttributes([
                .foregroundColor: theme.accentColor.withAlphaComponent(0.75),
                .font: theme.boldFont,
            ], range: NSRange(location: firstNonSpace, length: markerLen))
            let bodyStart = firstNonSpace + markerLen
            if bodyStart < end {
                styleInline(
                    range: NSRange(location: bodyStart, length: end - bodyStart),
                    in: ns,
                    storage: storage,
                    theme: theme,
                    defaultFont: theme.italicFont,
                    isBoldContext: false,
                    revealSyntax: revealSyntax
                )
            }
            return
        }

        // Bullet list: `- `, `* `, `+ ` (structural marker stays visible)
        if trimmedLen >= 2
            && (firstChar == 45 || firstChar == 42 || firstChar == 43)
            && ns.character(at: firstNonSpace + 1) == 32
        {
            storage.addAttribute(.paragraphStyle, value: theme.listParagraphStyle, range: lineRange)
            storage.addAttributes([
                .foregroundColor: theme.accentColor,
                .font: theme.boldFont,
            ], range: NSRange(location: firstNonSpace, length: 1))
            let bodyStart = firstNonSpace + 2
            let end = NSMaxRange(contentRange)
            if bodyStart < end {
                styleInline(
                    range: NSRange(location: bodyStart, length: end - bodyStart),
                    in: ns,
                    storage: storage,
                    theme: theme,
                    defaultFont: theme.bodyFont,
                    isBoldContext: false,
                    revealSyntax: revealSyntax
                )
            }
            return
        }

        // Ordered list: `1. ` (structural marker stays visible)
        if firstChar >= 48 && firstChar <= 57 {
            let end = NSMaxRange(contentRange)
            var scan = firstNonSpace
            while scan < end && ns.character(at: scan) >= 48 && ns.character(at: scan) <= 57 {
                scan += 1
            }
            if scan > firstNonSpace && scan + 1 < end && ns.character(at: scan) == 46 && ns.character(at: scan + 1) == 32 {
                let markerLen = (scan - firstNonSpace) + 1
                storage.addAttribute(.paragraphStyle, value: theme.listParagraphStyle, range: lineRange)
                storage.addAttributes([
                    .foregroundColor: theme.accentColor,
                    .font: theme.codeBoldFont,
                ], range: NSRange(location: firstNonSpace, length: markerLen))
                let bodyStart = firstNonSpace + markerLen + 1
                if bodyStart < end {
                    styleInline(
                        range: NSRange(location: bodyStart, length: end - bodyStart),
                        in: ns,
                        storage: storage,
                        theme: theme,
                        defaultFont: theme.bodyFont,
                        isBoldContext: false,
                        revealSyntax: revealSyntax
                    )
                }
                return
            }
        }

        // Standard paragraph line
        styleInline(
            range: contentRange,
            in: ns,
            storage: storage,
            theme: theme,
            defaultFont: theme.bodyFont,
            isBoldContext: false,
            revealSyntax: revealSyntax
        )
    }

    // MARK: - Inline Styling Scanner (Zero Regex, O(line))

    private static func styleInline(
        range: NSRange,
        in ns: NSString,
        storage: NSMutableAttributedString,
        theme: MarkdownEditorTheme,
        defaultFont: UIFont,
        isBoldContext: Bool,
        revealSyntax: Bool
    ) {
        let end = NSMaxRange(range)
        let markerAttrs = revealSyntax ? theme.visibleSyntaxAttributes : theme.hiddenSyntaxAttributes
        var i = range.location

        while i < end {
            let ch = ns.character(at: i)

            // Backslash escape
            if ch == 92 { // '\'
                if i + 1 < end {
                    let next = ns.character(at: i + 1)
                    // Anki inline math `\(...\)`
                    if next == 40, let close = findSequence(in: ns, from: i + 2, limit: end, first: 92, second: 41) {
                        let openRange = NSRange(location: i, length: 2)
                        let innerRange = NSRange(location: i + 2, length: close - (i + 2))
                        let closeRange = NSRange(location: close, length: 2)
                        if revealSyntax {
                            let full = NSRange(location: i, length: (close + 2) - i)
                            storage.addAttributes([
                                .font: theme.mathFont,
                                .backgroundColor: theme.mathBgColor,
                            ], range: full)
                            storage.addAttributes(theme.visibleSyntaxAttributes, range: openRange)
                            storage.addAttributes(theme.visibleSyntaxAttributes, range: closeRange)
                        } else {
                            storage.addAttributes(theme.hiddenSyntaxAttributes, range: openRange)
                            if innerRange.length > 0 {
                                storage.addAttributes([
                                    .font: theme.mathFont,
                                    .backgroundColor: theme.mathBgColor,
                                ], range: innerRange)
                            }
                            storage.addAttributes(theme.hiddenSyntaxAttributes, range: closeRange)
                        }
                        i = close + 2
                        continue
                    }
                    i += 2
                    continue
                }
                i += 1
                continue
            }

            // 1. Inline code: `...`
            if ch == 96 { // '`'
                var tickCount = 0
                var scan = i
                while scan < end && ns.character(at: scan) == 96 {
                    tickCount += 1
                    scan += 1
                }
                if let closeStart = findExactTicks(in: ns, from: scan, limit: end, count: tickCount) {
                    let closeEnd = closeStart + tickCount
                    let openRange = NSRange(location: i, length: tickCount)
                    let innerRange = NSRange(location: scan, length: closeStart - scan)
                    let closeRange = NSRange(location: closeStart, length: tickCount)
                    if revealSyntax {
                        let fullRange = NSRange(location: i, length: closeEnd - i)
                        storage.addAttributes([
                            .font: theme.codeFont,
                            .backgroundColor: theme.codeBgColor,
                        ], range: fullRange)
                        storage.addAttribute(.foregroundColor, value: theme.syntaxColor, range: openRange)
                        storage.addAttribute(.foregroundColor, value: theme.syntaxColor, range: closeRange)
                    } else {
                        storage.addAttributes(theme.hiddenSyntaxAttributes, range: openRange)
                        if innerRange.length > 0 {
                            storage.addAttributes([
                                .font: theme.codeFont,
                                .backgroundColor: theme.codeBgColor,
                            ], range: innerRange)
                        }
                        storage.addAttributes(theme.hiddenSyntaxAttributes, range: closeRange)
                    }
                    i = closeEnd
                    continue
                }
                i = scan
                continue
            }

            // 2. Cloze deletion: {{c1::answer}} or {{c1::answer::hint}}
            if ch == 123 && i + 5 < end && ns.character(at: i + 1) == 123 { // '{{'
                let cChar = ns.character(at: i + 2)
                if cChar == 99 || cChar == 67 { // 'c' or 'C'
                    if let cloze = matchCloze(in: ns, from: i, limit: end) {
                        if revealSyntax {
                            storage.addAttribute(.backgroundColor, value: theme.clozeBgColor, range: cloze.fullRange)
                            storage.addAttributes(theme.visibleSyntaxAttributes, range: cloze.openRange)
                            storage.addAttributes([
                                .font: isBoldContext ? defaultFont : theme.boldFont,
                                .foregroundColor: theme.accentTextColor,
                            ], range: cloze.answerRange)
                            if let sepRange = cloze.hintSeparatorRange {
                                storage.addAttributes(theme.visibleSyntaxAttributes, range: sepRange)
                            }
                            if let hintTextRange = cloze.hintTextRange, hintTextRange.length > 0 {
                                storage.addAttributes([
                                    .font: theme.markerFont,
                                    .foregroundColor: theme.mutedColor,
                                ], range: hintTextRange)
                            }
                            storage.addAttributes(theme.visibleSyntaxAttributes, range: cloze.closeRange)
                        } else {
                            storage.addAttributes(theme.hiddenSyntaxAttributes, range: cloze.openRange)
                            storage.addAttributes([
                                .font: isBoldContext ? defaultFont : theme.boldFont,
                                .foregroundColor: theme.accentTextColor,
                                .backgroundColor: theme.clozeBgColor,
                            ], range: cloze.answerRange)
                            if let sepRange = cloze.hintSeparatorRange {
                                if let hintTextRange = cloze.hintTextRange, hintTextRange.length > 0 {
                                    storage.addAttributes([
                                        .font: theme.hiddenSyntaxFont,
                                        .foregroundColor: UIColor.clear,
                                        .backgroundColor: theme.clozeBgColor,
                                    ], range: NSRange(location: sepRange.location, length: 1))
                                    storage.addAttributes([
                                        .font: theme.hiddenSyntaxFont,
                                        .foregroundColor: UIColor.clear,
                                        .kern: 5.0,
                                        .backgroundColor: theme.clozeBgColor,
                                    ], range: NSRange(location: sepRange.location + 1, length: 1))
                                    storage.addAttributes([
                                        .font: theme.rubyReadingFont,
                                        .foregroundColor: theme.mutedColor,
                                        .backgroundColor: theme.clozeBgColor,
                                    ], range: hintTextRange)
                                } else {
                                    storage.addAttributes(theme.hiddenSyntaxAttributes, range: sepRange)
                                }
                            }
                            storage.addAttributes(theme.hiddenSyntaxAttributes, range: cloze.closeRange)
                        }
                        i = NSMaxRange(cloze.fullRange)
                        continue
                    }
                }
            }

            // 3. Furigana: {base|reading}
            if ch == 123, let ruby = matchFurigana(in: ns, from: i, limit: end) {
                if revealSyntax {
                    storage.addAttribute(.foregroundColor, value: theme.syntaxColor, range: NSRange(location: i, length: 1))
                    storage.addAttribute(.foregroundColor, value: theme.syntaxColor, range: NSRange(location: ruby.pipeLoc, length: 1))
                    storage.addAttributes([
                        .font: theme.rubyReadingFont,
                        .foregroundColor: theme.mutedColor,
                    ], range: ruby.readingRange)
                    storage.addAttribute(.foregroundColor, value: theme.syntaxColor, range: NSRange(location: ruby.closeLoc, length: 1))
                } else {
                    storage.addAttributes(theme.hiddenSyntaxAttributes, range: NSRange(location: i, length: 1))
                    storage.addAttributes([
                        .font: theme.hiddenSyntaxFont,
                        .foregroundColor: UIColor.clear,
                        .kern: 2.0,
                    ], range: NSRange(location: ruby.pipeLoc, length: 1))
                    storage.addAttributes([
                        .font: theme.rubyReadingFont,
                        .foregroundColor: theme.mutedColor,
                    ], range: ruby.readingRange)
                    storage.addAttributes(theme.hiddenSyntaxAttributes, range: NSRange(location: ruby.closeLoc, length: 1))
                }
                i = ruby.closeLoc + 1
                continue
            }

            // 4. Inline math: $...$
            if ch == 36 { // '$'
                let isDouble = (i + 1 < end && ns.character(at: i + 1) == 36)
                let delimLen = isDouble ? 2 : 1
                let bodyStart = i + delimLen
                if bodyStart < end {
                    let closeLoc = isDouble
                        ? findSequence(in: ns, from: bodyStart, limit: end, first: 36, second: 36)
                        : findSingleDollarClose(in: ns, from: bodyStart, limit: end)
                    if let closeLoc, closeLoc > bodyStart {
                        let firstBody = ns.character(at: bodyStart)
                        let lastBody = ns.character(at: closeLoc - 1)
                        let looksLikeCurrency = !isDouble && (firstBody == 32 || lastBody == 32)
                        if !looksLikeCurrency {
                            let fullEnd = closeLoc + delimLen
                            let openRange = NSRange(location: i, length: delimLen)
                            let innerRange = NSRange(location: bodyStart, length: closeLoc - bodyStart)
                            let closeRange = NSRange(location: closeLoc, length: delimLen)
                            if revealSyntax {
                                let fullRange = NSRange(location: i, length: fullEnd - i)
                                storage.addAttributes([
                                    .font: theme.mathFont,
                                    .backgroundColor: theme.mathBgColor,
                                ], range: fullRange)
                                storage.addAttributes(theme.visibleSyntaxAttributes, range: openRange)
                                storage.addAttributes(theme.visibleSyntaxAttributes, range: closeRange)
                            } else {
                                storage.addAttributes(theme.hiddenSyntaxAttributes, range: openRange)
                                storage.addAttributes([
                                    .font: theme.mathFont,
                                    .backgroundColor: theme.mathBgColor,
                                ], range: innerRange)
                                storage.addAttributes(theme.hiddenSyntaxAttributes, range: closeRange)
                            }
                            i = fullEnd
                            continue
                        }
                    }
                }
            }

            // 5. Image or Link: ![alt](src) or [label](url)
            if ch == 33 || ch == 91 { // '!' or '['
                let isImage = ch == 33
                let bracketStart = isImage ? i + 1 : i
                if bracketStart < end && ns.character(at: bracketStart) == 91,
                   let link = matchLink(in: ns, from: i, bracketStart: bracketStart, limit: end)
                {
                    let isAsset = ns.substring(with: link.urlRange).hasPrefix("asset:")
                    if isAsset {
                        // Compress visual noise of 64-char SHA-256 asset references while keeping raw text intact
                        storage.addAttributes([
                            .font: theme.compactTokenFont,
                            .foregroundColor: theme.syntaxColor,
                            .backgroundColor: theme.codeBgColor,
                        ], range: link.fullRange)
                        if link.labelRange.length > 0 {
                            storage.addAttribute(.foregroundColor, value: theme.accentTextColor, range: link.labelRange)
                        }
                    } else if !isImage && !revealSyntax && link.labelRange.length > 0 {
                        // Collapse `[` and `](url)` on inactive lines so links read cleanly
                        storage.addAttributes(theme.hiddenSyntaxAttributes, range: NSRange(location: i, length: 1))
                        storage.addAttributes([
                            .foregroundColor: theme.accentColor,
                            .underlineStyle: NSUnderlineStyle.single.rawValue,
                        ], range: link.labelRange)
                        let tailStart = NSMaxRange(link.labelRange)
                        let tailLen = NSMaxRange(link.fullRange) - tailStart
                        if tailLen > 0 {
                            storage.addAttributes(theme.hiddenSyntaxAttributes, range: NSRange(location: tailStart, length: tailLen))
                        }
                    } else {
                        storage.addAttribute(.foregroundColor, value: theme.syntaxColor, range: NSRange(location: i, length: isImage ? 2 : 1))
                        if link.labelRange.length > 0 {
                            storage.addAttributes([
                                .foregroundColor: theme.accentColor,
                                .underlineStyle: isImage ? 0 : NSUnderlineStyle.single.rawValue,
                            ], range: link.labelRange)
                        }
                        let tailStart = NSMaxRange(link.labelRange)
                        let tailLen = NSMaxRange(link.fullRange) - tailStart
                        if tailLen > 0 {
                            storage.addAttributes([
                                .font: theme.compactTokenFont,
                                .foregroundColor: theme.syntaxColor,
                            ], range: NSRange(location: tailStart, length: tailLen))
                        }
                    }
                    i = NSMaxRange(link.fullRange)
                    continue
                }
            }

            // 6. Bold+Italic `***...***`, Bold `**...**`, Italic `*...*`
            if ch == 42 { // '*'
                if i + 2 < end && ns.character(at: i + 1) == 42 && ns.character(at: i + 2) == 42 {
                    if let close = findTripleChar(in: ns, from: i + 3, limit: end, ch: 42), close > i + 3 {
                        storage.addAttributes(markerAttrs, range: NSRange(location: i, length: 3))
                        storage.addAttribute(.font, value: theme.boldItalicFont, range: NSRange(location: i + 3, length: close - (i + 3)))
                        storage.addAttributes(markerAttrs, range: NSRange(location: close, length: 3))
                        i = close + 3
                        continue
                    }
                } else if i + 1 < end && ns.character(at: i + 1) == 42 {
                    if let close = findSequence(in: ns, from: i + 2, limit: end, first: 42, second: 42), close > i + 2 {
                        let innerRange = NSRange(location: i + 2, length: close - (i + 2))
                        storage.addAttributes(markerAttrs, range: NSRange(location: i, length: 2))
                        storage.addAttribute(.font, value: isBoldContext ? defaultFont : theme.boldFont, range: innerRange)
                        storage.addAttributes(markerAttrs, range: NSRange(location: close, length: 2))
                        i = close + 2
                        continue
                    }
                } else if i + 1 < end && ns.character(at: i + 1) != 32 {
                    if let close = findSingleDelimiter(in: ns, from: i + 1, limit: end, ch: 42), close > i + 1 {
                        let innerRange = NSRange(location: i + 1, length: close - (i + 1))
                        storage.addAttributes(markerAttrs, range: NSRange(location: i, length: 1))
                        storage.addAttribute(.font, value: isBoldContext ? theme.boldItalicFont : theme.italicFont, range: innerRange)
                        storage.addAttributes(markerAttrs, range: NSRange(location: close, length: 1))
                        i = close + 1
                        continue
                    }
                }
            }

            // 7. Strikethrough `~~...~~`
            if ch == 126 && i + 1 < end && ns.character(at: i + 1) == 126 { // '~~'
                if let close = findSequence(in: ns, from: i + 2, limit: end, first: 126, second: 126), close > i + 2 {
                    let innerRange = NSRange(location: i + 2, length: close - (i + 2))
                    storage.addAttributes(markerAttrs, range: NSRange(location: i, length: 2))
                    storage.addAttributes([
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .foregroundColor: theme.mutedColor,
                    ], range: innerRange)
                    storage.addAttributes(markerAttrs, range: NSRange(location: close, length: 2))
                    i = close + 2
                    continue
                }
            }

            i += 1
        }
    }

    // MARK: - Lightweight Code Block Line Highlighter

    private static func highlightCodeLine(
        _ lineRange: NSRange,
        in ns: NSString,
        storage: NSMutableAttributedString,
        theme: MarkdownEditorTheme
    ) {
        let end = NSMaxRange(lineRange)
        var i = lineRange.location

        while i < end {
            let ch = ns.character(at: i)

            // Line comments: // or -- or #
            if (ch == 47 && i + 1 < end && ns.character(at: i + 1) == 47)
                || (ch == 45 && i + 1 < end && ns.character(at: i + 1) == 45)
                || ch == 35
            {
                storage.addAttribute(.foregroundColor, value: theme.codeCommentColor, range: NSRange(location: i, length: end - i))
                return
            }

            // Strings: "..." or '...'
            if ch == 34 || ch == 39 {
                let start = i
                i += 1
                while i < end {
                    let cur = ns.character(at: i)
                    if cur == 92 && i + 1 < end {
                        i += 2
                        continue
                    }
                    if cur == ch {
                        i += 1
                        break
                    }
                    i += 1
                }
                storage.addAttribute(.foregroundColor, value: theme.codeStringColor, range: NSRange(location: start, length: i - start))
                continue
            }

            // Numbers
            if ch >= 48 && ch <= 57 {
                let start = i
                i += 1
                while i < end {
                    let cur = ns.character(at: i)
                    if (cur >= 48 && cur <= 57) || cur == 46 || cur == 95 || cur == 120 || (cur >= 97 && cur <= 102) {
                        i += 1
                    } else {
                        break
                    }
                }
                storage.addAttribute(.foregroundColor, value: theme.codeNumberColor, range: NSRange(location: start, length: i - start))
                continue
            }

            // Identifiers / Keywords
            if isIdentStart(ch) {
                let start = i
                i += 1
                while i < end && isIdentContinue(ns.character(at: i)) {
                    i += 1
                }
                let wordRange = NSRange(location: start, length: i - start)
                let word = ns.substring(with: wordRange)
                if codeKeywords.contains(word) {
                    storage.addAttributes([
                        .foregroundColor: theme.codeKeywordColor,
                        .font: theme.codeBoldFont,
                    ], range: wordRange)
                }
                continue
            }

            i += 1
        }
    }

    // MARK: - Helper Matchers

    private struct ClozeMatch {
        let fullRange: NSRange
        let openRange: NSRange
        let answerRange: NSRange
        let hintSeparatorRange: NSRange?
        let hintTextRange: NSRange?
        let closeRange: NSRange
    }

    private static func matchCloze(in ns: NSString, from start: Int, limit: Int) -> ClozeMatch? {
        // Expect `{{c<digits>::...}}`
        var idx = start + 3
        let numStart = idx
        while idx < limit && ns.character(at: idx) >= 48 && ns.character(at: idx) <= 57 {
            idx += 1
        }
        guard idx > numStart, idx + 1 < limit, ns.character(at: idx) == 58, ns.character(at: idx + 1) == 58 else {
            return nil
        }
        let bodyStart = idx + 2
        let openRange = NSRange(location: start, length: bodyStart - start)

        var depth = 0
        var hintSep: Int? = nil
        var j = bodyStart
        while j < limit {
            let c = ns.character(at: j)
            if c == 92 && j + 1 < limit {
                j += 2
                continue
            }
            if c == 123 { // '{'
                depth += 1
                j += 1
                continue
            }
            if c == 125 { // '}'
                if depth == 0 && j + 1 < limit && ns.character(at: j + 1) == 125 {
                    let closeRange = NSRange(location: j, length: 2)
                    let fullRange = NSRange(location: start, length: (j + 2) - start)
                    if let sep = hintSep {
                        let sepRange = NSRange(location: sep, length: 2)
                        let textStart = sep + 2
                        let textRange = NSRange(location: textStart, length: max(0, j - textStart))
                        return ClozeMatch(
                            fullRange: fullRange,
                            openRange: openRange,
                            answerRange: NSRange(location: bodyStart, length: sep - bodyStart),
                            hintSeparatorRange: sepRange,
                            hintTextRange: textRange,
                            closeRange: closeRange
                        )
                    }
                    return ClozeMatch(
                        fullRange: fullRange,
                        openRange: openRange,
                        answerRange: NSRange(location: bodyStart, length: j - bodyStart),
                        hintSeparatorRange: nil,
                        hintTextRange: nil,
                        closeRange: closeRange
                    )
                }
                depth = max(0, depth - 1)
                j += 1
                continue
            }
            if depth == 0 && hintSep == nil && c == 58 && j + 1 < limit && ns.character(at: j + 1) == 58 {
                hintSep = j
                j += 2
                continue
            }
            j += 1
        }
        return nil
    }

    private struct FuriganaMatch {
        let pipeLoc: Int
        let readingRange: NSRange
        let closeLoc: Int
    }

    private static func matchFurigana(in ns: NSString, from start: Int, limit: Int) -> FuriganaMatch? {
        var pipeLoc: Int? = nil
        var j = start + 1
        while j < limit {
            let c = ns.character(at: j)
            if c == 123 || c == 10 { return nil } // nested '{' or newline
            if c == 124 { // '|'
                if pipeLoc != nil { return nil }
                pipeLoc = j
            } else if c == 125 { // '}'
                guard let pipe = pipeLoc, pipe > start + 1, j > pipe + 1 else { return nil }
                return FuriganaMatch(
                    pipeLoc: pipe,
                    readingRange: NSRange(location: pipe + 1, length: j - (pipe + 1)),
                    closeLoc: j
                )
            }
            j += 1
        }
        return nil
    }

    private struct LinkMatch {
        let fullRange: NSRange
        let labelRange: NSRange
        let urlRange: NSRange
    }

    private static func matchLink(in ns: NSString, from start: Int, bracketStart: Int, limit: Int) -> LinkMatch? {
        var j = bracketStart + 1
        var closeBracket: Int? = nil
        while j < limit {
            let c = ns.character(at: j)
            if c == 92 && j + 1 < limit { j += 2; continue }
            if c == 93 { closeBracket = j; break } // ']'
            j += 1
        }
        guard let cb = closeBracket, cb + 2 < limit, ns.character(at: cb + 1) == 40 else { return nil } // '('
        var k = cb + 2
        while k < limit {
            let c = ns.character(at: k)
            if c == 41 { // ')'
                return LinkMatch(
                    fullRange: NSRange(location: start, length: (k + 1) - start),
                    labelRange: NSRange(location: bracketStart + 1, length: cb - (bracketStart + 1)),
                    urlRange: NSRange(location: cb + 2, length: k - (cb + 2))
                )
            }
            k += 1
        }
        return nil
    }

    private static func trimTrailingNewlines(_ range: NSRange, in ns: NSString) -> NSRange {
        var end = NSMaxRange(range)
        while end > range.location {
            let c = ns.character(at: end - 1)
            if c == 10 || c == 13 {
                end -= 1
            } else {
                break
            }
        }
        return NSRange(location: range.location, length: end - range.location)
    }

    private static func skipLeadingSpaces(in ns: NSString, range: NSRange) -> Int {
        var idx = range.location
        let end = NSMaxRange(range)
        while idx < end && (ns.character(at: idx) == 32 || ns.character(at: idx) == 9) {
            idx += 1
        }
        return idx
    }

    private static func parseFenceOpener(in ns: NSString, lineRange: NSRange) -> (ch: unichar, count: Int, infoRange: NSRange)? {
        let end = NSMaxRange(lineRange)
        var idx = lineRange.location
        var spaces = 0
        while idx < end && spaces < 3 && ns.character(at: idx) == 32 {
            idx += 1
            spaces += 1
        }
        guard idx < end else { return nil }
        let ch = ns.character(at: idx)
        guard ch == 96 || ch == 126 else { return nil } // '`' or '~'
        var count = 0
        var scan = idx
        while scan < end && ns.character(at: scan) == ch {
            count += 1
            scan += 1
        }
        guard count >= 3 else { return nil }
        if ch == 96 {
            for k in scan..<end where ns.character(at: k) == 96 {
                return nil
            }
        }
        return (ch, count, NSRange(location: scan, length: end - scan))
    }

    private static func isFenceCloser(in ns: NSString, lineRange: NSRange, ch: unichar, minCount: Int) -> Bool {
        let end = NSMaxRange(lineRange)
        var idx = lineRange.location
        var spaces = 0
        while idx < end && spaces < 3 && ns.character(at: idx) == 32 {
            idx += 1
            spaces += 1
        }
        var count = 0
        var scan = idx
        while scan < end && ns.character(at: scan) == ch {
            count += 1
            scan += 1
        }
        guard count >= minCount else { return false }
        while scan < end {
            let c = ns.character(at: scan)
            if c != 32 && c != 9 { return false }
            scan += 1
        }
        return true
    }

    private static func updateFenceState(
        in ns: NSString,
        lineRange: NSRange,
        openFence: inout (ch: unichar, count: Int)?
    ) {
        if let current = openFence {
            if isFenceCloser(in: ns, lineRange: lineRange, ch: current.ch, minCount: current.count) {
                openFence = nil
            }
        } else if let opened = parseFenceOpener(in: ns, lineRange: lineRange) {
            openFence = (opened.ch, opened.count)
        }
    }

    private static func findExactTicks(in ns: NSString, from start: Int, limit: Int, count: Int) -> Int? {
        var i = start
        while i < limit {
            if ns.character(at: i) == 96 {
                var run = 0
                let runStart = i
                while i < limit && ns.character(at: i) == 96 {
                    run += 1
                    i += 1
                }
                if run == count { return runStart }
                continue
            }
            i += 1
        }
        return nil
    }

    private static func findSequence(in ns: NSString, from start: Int, limit: Int, first: unichar, second: unichar) -> Int? {
        var i = start
        while i + 1 < limit {
            let c = ns.character(at: i)
            if c == 92 && first != 92 {
                i += 2
                continue
            }
            if c == first && ns.character(at: i + 1) == second {
                return i
            }
            i += 1
        }
        return nil
    }

    private static func findTripleChar(in ns: NSString, from start: Int, limit: Int, ch: unichar) -> Int? {
        var i = start
        while i + 2 < limit {
            if ns.character(at: i) == 92 { i += 2; continue }
            if ns.character(at: i) == ch && ns.character(at: i + 1) == ch && ns.character(at: i + 2) == ch {
                return i
            }
            i += 1
        }
        return nil
    }

    private static func findSingleDelimiter(in ns: NSString, from start: Int, limit: Int, ch: unichar) -> Int? {
        var i = start
        while i < limit {
            let c = ns.character(at: i)
            if c == 92 { i += 2; continue }
            if c == ch {
                let prevIsSpace = i > start && ns.character(at: i - 1) == 32
                let nextIsSame = i + 1 < limit && ns.character(at: i + 1) == ch
                if !prevIsSpace && !nextIsSame {
                    return i
                }
                if nextIsSame {
                    i += 2
                    continue
                }
            }
            i += 1
        }
        return nil
    }

    private static func findSingleDollarClose(in ns: NSString, from start: Int, limit: Int) -> Int? {
        var i = start
        while i < limit {
            let c = ns.character(at: i)
            if c == 92 { i += 2; continue }
            if c == 36 {
                let after = i + 1
                let followedByDigit = after < limit && ns.character(at: after) >= 48 && ns.character(at: after) <= 57
                if !followedByDigit {
                    return i
                }
            }
            i += 1
        }
        return nil
    }

    private static func isIdentStart(_ c: unichar) -> Bool {
        (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
    }

    private static func isIdentContinue(_ c: unichar) -> Bool {
        isIdentStart(c) || (c >= 48 && c <= 57)
    }
}

// MARK: - Incremental TextKit 2 NSTextStorage

/// Custom `NSTextStorage` backing `RemRichTextView` via `NSTextContentStorage` (TextKit 2).
/// Re-styles only the dirty paragraph on each keystroke inside `processEditing()`, preserving
/// native `undoManager`, IME `markedTextRange`, and 120fps typing performance.
final class RemMarkdownTextStorage: NSTextStorage {
    private let backingStore = NSMutableAttributedString()
    var theme: MarkdownEditorTheme
    var isLiveStylingEnabled: Bool = true
    var activeRevealRange: NSRange? = nil
    var hidesInactiveSyntax: Bool = true {
        didSet {
            if hidesInactiveSyntax != oldValue {
                restyleAll()
            }
        }
    }

    init(theme: MarkdownEditorTheme) {
        self.theme = theme
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var string: String {
        backingStore.string
    }

    override func attributes(at location: Int, effectiveRange range: NSRangePointer?) -> [NSAttributedString.Key: Any] {
        backingStore.attributes(at: location, effectiveRange: range)
    }

    override func replaceCharacters(in range: NSRange, with str: String) {
        beginEditing()
        backingStore.replaceCharacters(in: range, with: str)
        edited(.editedCharacters, range: range, changeInLength: (str as NSString).length - range.length)
        endEditing()
    }

    override func setAttributes(_ attrs: [NSAttributedString.Key: Any]?, range: NSRange) {
        beginEditing()
        backingStore.setAttributes(attrs, range: range)
        edited(.editedAttributes, range: range, changeInLength: 0)
        endEditing()
    }

    override func processEditing() {
        if editedMask.contains(.editedCharacters) {
            let ns = backingStore.string as NSString
            let totalLen = ns.length

            if let current = activeRevealRange {
                if totalLen == 0 {
                    activeRevealRange = NSRange(location: 0, length: 0)
                } else {
                    let delta = changeInLength
                    let editStart = editedRange.location
                    let oldEditLen = max(0, editedRange.length - delta)
                    let oldEditEnd = editStart + oldEditLen
                    var loc = current.location
                    var len = current.length

                    if oldEditEnd < loc {
                        loc = max(0, loc + delta)
                    } else if editStart <= loc + len {
                        let newStart = min(loc, editStart)
                        let newEnd = max(loc + len + delta, NSMaxRange(editedRange))
                        loc = max(0, newStart)
                        len = max(0, newEnd - loc)
                    }

                    let clampedLoc = max(0, min(loc, totalLen))
                    let clampedLen = max(0, min(len, totalLen - clampedLoc))
                    activeRevealRange = ns.paragraphRange(for: NSRange(location: clampedLoc, length: clampedLen))
                }
            }

            if isLiveStylingEnabled && totalLen > 0 {
                let dirty = MarkdownLiveStyler.dirtyRange(for: editedRange, in: ns)
                let effectiveReveal: NSRange? = hidesInactiveSyntax
                    ? activeRevealRange
                    : NSRange(location: 0, length: totalLen)
                let styled = MarkdownLiveStyler.styleRange(
                    dirty,
                    in: backingStore,
                    theme: theme,
                    activeRevealRange: effectiveReveal
                )
                edited(.editedAttributes, range: styled, changeInLength: 0)
            }
        }
        super.processEditing()
    }

    /// Incrementally updates the Bear 2–style revealed paragraph range, re-styling ONLY the old
    /// and new paragraphs inside `beginEditing()`/`endEditing()` without mutating `backingStore.string`
    /// or touching `undoManager`. Returns `true` if `activeRevealRange` changed.
    @discardableResult
    func updateActiveRevealRange(_ nextRange: NSRange?) -> Bool {
        let ns = backingStore.string as NSString
        let totalLen = ns.length

        let normalizedNext: NSRange?
        if let nextRange {
            if totalLen == 0 {
                normalizedNext = NSRange(location: 0, length: 0)
            } else {
                let safeLoc = max(0, min(nextRange.location, totalLen))
                let safeLen = max(0, min(nextRange.length, totalLen - safeLoc))
                normalizedNext = ns.paragraphRange(for: NSRange(location: safeLoc, length: safeLen))
            }
        } else {
            normalizedNext = nil
        }

        guard normalizedNext != activeRevealRange else { return false }
        let previousRange = activeRevealRange
        activeRevealRange = normalizedNext

        guard isLiveStylingEnabled, hidesInactiveSyntax, totalLen > 0 else { return true }

        var rangesToStyle: [NSRange] = []
        if let prev = previousRange {
            let pLoc = max(0, min(prev.location, totalLen))
            let pLen = max(0, min(prev.length, totalLen - pLoc))
            let prevPara = ns.paragraphRange(for: NSRange(location: pLoc, length: pLen))
            if prevPara.length > 0 {
                rangesToStyle.append(prevPara)
            }
        }
        if let next = normalizedNext, next.length > 0 {
            if let first = rangesToStyle.first {
                if first == next {
                    // Already scheduled
                } else if NSIntersectionRange(first, next).length > 0
                    || NSMaxRange(first) == next.location
                    || NSMaxRange(next) == first.location
                {
                    rangesToStyle = [NSUnionRange(first, next)]
                } else {
                    rangesToStyle.append(next)
                }
            } else {
                rangesToStyle.append(next)
            }
        }

        guard !rangesToStyle.isEmpty else { return true }

        for target in rangesToStyle {
            beginEditing()
            let styled = MarkdownLiveStyler.styleRange(
                target,
                in: backingStore,
                theme: theme,
                activeRevealRange: normalizedNext
            )
            if styled.length > 0 {
                edited(.editedAttributes, range: styled, changeInLength: 0)
            }
            endEditing()
        }
        return true
    }

    /// Re-applies live styles across the entire document when traits (Dark/Light, Dynamic Type,
    /// High Contrast) or base typography change.
    func updateTheme(_ newTheme: MarkdownEditorTheme) {
        guard newTheme.key != theme.key else { return }
        theme = newTheme
        restyleAll()
    }

    func restyleAll() {
        let ns = backingStore.string as NSString
        let len = ns.length
        guard len > 0 else { return }
        beginEditing()
        if isLiveStylingEnabled {
            let full = NSRange(location: 0, length: len)
            let effectiveReveal: NSRange? = hidesInactiveSyntax ? activeRevealRange : full
            MarkdownLiveStyler.styleRange(full, in: backingStore, theme: theme, activeRevealRange: effectiveReveal)
            edited(.editedAttributes, range: full, changeInLength: 0)
        }
        endEditing()
    }
}
