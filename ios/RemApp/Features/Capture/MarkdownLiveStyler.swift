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

        init(
            basePointSize: CGFloat,
            baseWeight: UIFont.Weight,
            traitCollection: UITraitCollection
        ) {
            self.basePointSize = basePointSize
            self.baseWeightRaw = baseWeight.rawValue
            self.userInterfaceStyle = traitCollection.userInterfaceStyle
            self.contentSizeCategory = traitCollection.preferredContentSizeCategory
            self.accessibilityContrast = traitCollection.accessibilityContrast
            self.userInterfaceLevel = traitCollection.userInterfaceLevel
        }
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
    let h1ItalicFont: UIFont
    let h2ItalicFont: UIFont
    let h3ItalicFont: UIFont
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
            baseWeight: baseWeight,
            traitCollection: traitCollection
        )

        let metrics = UIFontMetrics(forTextStyle: .body)
        let rawBody = UIFont.systemFont(ofSize: basePointSize, weight: baseWeight)
        let scaledBody = metrics.scaledFont(for: rawBody, compatibleWith: traitCollection)
        let scaledSize = scaledBody.pointSize

        self.bodyFont = scaledBody
        self.boldFont = Self.font(size: scaledSize, weight: baseWeight == .semibold ? .heavy : .bold, italic: false)
        self.italicFont = Self.font(size: scaledSize, weight: baseWeight, italic: true)
        self.boldItalicFont = Self.font(size: scaledSize, weight: baseWeight == .semibold ? .heavy : .bold, italic: true)

        let h1Size = round(scaledSize * 1.28)
        let h2Size = round(scaledSize * 1.15)
        let h3Size = round(scaledSize * 1.06)
        self.h1Font = UIFont.systemFont(ofSize: h1Size, weight: .bold)
        self.h2Font = UIFont.systemFont(ofSize: h2Size, weight: .bold)
        self.h3Font = UIFont.systemFont(ofSize: h3Size, weight: .semibold)
        self.h1ItalicFont = Self.font(size: h1Size, weight: .bold, italic: true)
        self.h2ItalicFont = Self.font(size: h2Size, weight: .bold, italic: true)
        self.h3ItalicFont = Self.font(size: h3Size, weight: .semibold, italic: true)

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

    /// Multi-line block state at a line boundary (fenced code block or display math block).
    struct BlockState {
        var openFence: (ch: unichar, count: Int)? = nil
        var inMathBlock: Bool = false

        var inCodeFence: Bool { openFence != nil }
    }

    /// Computes the minimal UTF-16 range that needs re-styling after an edit at `editedRange`.
    /// Normally this is just the enclosing paragraph(s); if a code fence delimiter (` ``` ` or `~~~`)
    /// or display math block delimiter (`$$`) is present or was touched prior to the edit, expands
    /// cleanly to EOF so multi-line block parity stays exact without O(N) full-document scans.
    static func dirtyRange(
        for editedRange: NSRange,
        in text: NSString,
        previousTextTouchedBlockDelimiter: Bool = false
    ) -> NSRange {
        let len = text.length
        guard len > 0 else { return NSRange(location: 0, length: 0) }
        let safeLoc = max(0, min(editedRange.location, len))
        let safeLen = max(0, min(editedRange.length, len - safeLoc))
        var range = text.paragraphRange(for: NSRange(location: safeLoc, length: safeLen))

        if previousTextTouchedBlockDelimiter || rangeHasBlockDelimiter(in: text, range: range) {
            range = NSRange(location: range.location, length: len - range.location)
        }
        return range
    }

    /// Fast O(range) UTF-16 scan checking whether any line in `range` is a code fence opener/closer
    /// (` ``` ` or `~~~`) or a display math block delimiter (`$$`).
    static func rangeHasBlockDelimiter(in ns: NSString, range: NSRange) -> Bool {
        let totalLen = ns.length
        guard totalLen > 0, range.length > 0 else { return false }
        let clampedLoc = max(0, min(range.location, totalLen))
        let clampedEnd = max(clampedLoc, min(NSMaxRange(range), totalLen))
        var cursor = clampedLoc
        while cursor < clampedEnd {
            let lineRange = ns.lineRange(for: NSRange(location: cursor, length: 0))
            let contentRange = trimTrailingNewlines(lineRange, in: ns)
            if lineIsBlockDelimiterCandidate(in: ns, lineRange: contentRange) {
                return true
            }
            let next = NSMaxRange(lineRange)
            if next <= cursor { break }
            cursor = next
        }
        return false
    }

    /// Computes the CommonMark code-fence and `$$` math-block state entering `location`.
    /// Shared by `MarkdownLiveStyler`, `MarkdownFormatter.smartNewlinePatch`, and
    /// `MarkdownFormatter.activeMarks` so fence rules never diverge.
    static func blockState(before location: Int, in ns: NSString) -> BlockState {
        let totalLen = ns.length
        let clampedTarget = max(0, min(location, totalLen))
        guard clampedTarget > 0 else { return BlockState() }

        // Fast SIMD prefix pre-check on `[0..<clampedTarget]` only (never scans past target).
        let prefixRange = NSRange(location: 0, length: clampedTarget)
        let hasBacktickFence = ns.range(of: "```", options: [], range: prefixRange).location != NSNotFound
        let hasTildeFence = !hasBacktickFence
            && ns.range(of: "~~~", options: [], range: prefixRange).location != NSNotFound
        let hasMathFence = ns.range(of: "$$", options: [], range: prefixRange).location != NSNotFound
        guard hasBacktickFence || hasTildeFence || hasMathFence else {
            return BlockState()
        }

        var state = BlockState()
        var scan = 0
        while scan < clampedTarget {
            let lineRange = ns.lineRange(for: NSRange(location: scan, length: 0))
            let contentRange = trimTrailingNewlines(lineRange, in: ns)
            updateBlockState(in: ns, lineRange: contentRange, state: &state)
            let next = NSMaxRange(lineRange)
            if next <= scan { break }
            scan = next
        }
        return state
    }

    /// Returns the UTF-16 length of a leading Bear-style collapsed syntax marker at the start
    /// of `contentRange` (e.g. `## `, `**`, `*`, `~~`, `` ` ``, `$`, `{{c1::`), or `0` if none.
    /// Structural visible markers (`- `, `1. `, `> `) return `0`.
    static func leadingCollapsedMarkerLength(in ns: NSString, contentRange: NSRange) -> Int {
        guard contentRange.length > 0 else { return 0 }
        let start = contentRange.location
        let end = NSMaxRange(contentRange)
        let firstNonSpace = skipLeadingSpaces(in: ns, range: contentRange)
        guard firstNonSpace < end else { return 0 }
        let firstChar = ns.character(at: firstNonSpace)

        // ATX Heading: `# `, `## `, ... `###### `
        if firstChar == 35 {
            var hashes = 0
            var scan = firstNonSpace
            while scan < end && ns.character(at: scan) == 35 && hashes < 6 {
                hashes += 1
                scan += 1
            }
            if hashes >= 1 && scan < end && ns.character(at: scan) == 32 {
                return (scan + 1) - start
            }
        }

        // Single-line display math `$$...$$` (with optional leading/trailing spaces)
        if firstChar == 36 && firstNonSpace + 1 < end && ns.character(at: firstNonSpace + 1) == 36 {
            let trimmedEnd = trimTrailingSpaces(in: ns, start: firstNonSpace, end: end)
            if let closeLoc = findSequence(in: ns, from: firstNonSpace + 2, limit: trimmedEnd, first: 36, second: 36),
               closeLoc == trimmedEnd - 2,
               closeLoc > firstNonSpace + 2
            {
                return (firstNonSpace + 2) - start
            }
        }

        // Only inspect inline opening delimiters when the line actually begins at `start`
        guard firstNonSpace == start else { return 0 }

        // Backslash-paren inline math `\(...\)`
        if firstChar == 92 && start + 1 < end && ns.character(at: start + 1) == 40 {
            if findSequence(in: ns, from: start + 2, limit: end, first: 92, second: 41) != nil {
                return 2
            }
        }

        // Inline code `` `...` ``
        if firstChar == 96 {
            var tickCount = 0
            var scan = start
            while scan < end && ns.character(at: scan) == 96 {
                tickCount += 1
                scan += 1
            }
            if findExactTicks(in: ns, from: scan, limit: end, count: tickCount) != nil {
                return tickCount
            }
        }

        // Cloze `{{cN::...}}`
        if firstChar == 123 && start + 5 < end && ns.character(at: start + 1) == 123 {
            let cChar = ns.character(at: start + 2)
            if (cChar == 99 || cChar == 67), let cloze = matchCloze(in: ns, from: start, limit: end) {
                return cloze.openRange.length
            }
        }

        // Furigana `{base|reading}`
        if firstChar == 123, matchFurigana(in: ns, from: start, limit: end) != nil {
            return 1
        }

        // Inline math `$...$` or `$$...$$`
        if firstChar == 36 {
            let isDouble = (start + 1 < end && ns.character(at: start + 1) == 36)
            let delimLen = isDouble ? 2 : 1
            let bodyStart = start + delimLen
            if bodyStart < end {
                let closeLoc = isDouble
                    ? findSequence(in: ns, from: bodyStart, limit: end, first: 36, second: 36)
                    : findSingleDollarClose(in: ns, from: bodyStart, limit: end)
                if let closeLoc, closeLoc > bodyStart {
                    let firstBody = ns.character(at: bodyStart)
                    let lastBody = ns.character(at: closeLoc - 1)
                    if isDouble || (firstBody != 32 && lastBody != 32) {
                        return delimLen
                    }
                }
            }
        }

        // Non-asset link `[label](url)`
        if firstChar == 91, let link = matchLink(in: ns, from: start, bracketStart: start, limit: end) {
            if link.labelRange.length > 0 && !ns.substring(with: link.urlRange).hasPrefix("asset:") {
                return 1
            }
        }

        // Bold+Italic `***...***`, Bold `**...**`, Italic `*...*`
        if firstChar == 42 {
            if start + 2 < end && ns.character(at: start + 1) == 42 && ns.character(at: start + 2) == 42 {
                if let close = findTripleChar(in: ns, from: start + 3, limit: end, ch: 42), close > start + 3 {
                    return 3
                }
            } else if start + 1 < end && ns.character(at: start + 1) == 42 {
                if let close = findSequence(in: ns, from: start + 2, limit: end, first: 42, second: 42), close > start + 2 {
                    return 2
                }
            } else if start + 1 < end && ns.character(at: start + 1) != 32 {
                if let close = findSingleDelimiter(in: ns, from: start + 1, limit: end, ch: 42), close > start + 1 {
                    return 1
                }
            }
        }

        // Strikethrough `~~...~~`
        if firstChar == 126 && start + 1 < end && ns.character(at: start + 1) == 126 {
            if let close = findSequence(in: ns, from: start + 2, limit: end, first: 126, second: 126), close > start + 2 {
                return 2
            }
        }

        return 0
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
        styleRangeInternal(
            targetRange,
            in: storage,
            theme: theme,
            activeRevealRange: activeRevealRange,
            mayHaveBlockDelimiters: true
        ).styledRange
    }

    @discardableResult
    internal static func styleRangeInternal(
        _ targetRange: NSRange,
        in storage: NSMutableAttributedString,
        theme: MarkdownEditorTheme,
        activeRevealRange: NSRange? = nil,
        mayHaveBlockDelimiters: Bool
    ) -> (styledRange: NSRange, sawBlockDelimiter: Bool) {
        let ns = storage.string as NSString
        let totalLen = ns.length
        guard totalLen > 0 else { return (NSRange(location: 0, length: 0), false) }

        let safeLoc = max(0, min(targetRange.location, totalLen))
        let safeLen = max(0, min(targetRange.length, totalLen - safeLoc))
        let range = ns.paragraphRange(for: NSRange(location: safeLoc, length: safeLen))
        guard range.length > 0 else { return (range, false) }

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

        // 2. Determine fenced code block & multi-line math block state entering `range.location`.
        var state = (range.location > 0 && mayHaveBlockDelimiters)
            ? blockState(before: range.location, in: ns)
            : BlockState()
        var sawBlockDelimiter = state.inCodeFence || state.inMathBlock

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

            if let fence = state.openFence {
                sawBlockDelimiter = true
                if isFenceCloser(in: ns, lineRange: contentRange, ch: fence.ch, minCount: fence.count) {
                    storage.addAttributes([
                        .font: theme.markerFont,
                        .foregroundColor: theme.syntaxColor,
                        .backgroundColor: theme.codeBlockBgColor,
                        .paragraphStyle: theme.codeBlockParagraphStyle,
                    ], range: lineRange)
                    state.openFence = nil
                } else {
                    storage.addAttributes([
                        .font: theme.codeFont,
                        .foregroundColor: theme.textColor,
                        .backgroundColor: theme.codeBlockBgColor,
                        .paragraphStyle: theme.codeBlockParagraphStyle,
                    ], range: lineRange)
                    highlightCodeLine(contentRange, in: ns, storage: storage, theme: theme)
                }
            } else if state.inMathBlock {
                sawBlockDelimiter = true
                if let closingRange = parseMathBlockCloser(in: ns, lineRange: contentRange) {
                    let beforeCloseLen = closingRange.location - contentRange.location
                    if beforeCloseLen > 0 {
                        storage.addAttributes([
                            .font: theme.mathFont,
                            .backgroundColor: theme.mathBgColor,
                        ], range: NSRange(location: contentRange.location, length: beforeCloseLen))
                    }
                    if revealLine {
                        storage.addAttributes([
                            .font: theme.markerFont,
                            .foregroundColor: theme.syntaxColor,
                            .backgroundColor: theme.mathBgColor,
                        ], range: closingRange)
                    } else {
                        storage.addAttributes(theme.hiddenSyntaxAttributes, range: closingRange)
                    }
                    state.inMathBlock = false
                } else {
                    storage.addAttributes([
                        .font: theme.mathFont,
                        .backgroundColor: theme.mathBgColor,
                    ], range: lineRange)
                }
            } else if let opened = parseFenceOpener(in: ns, lineRange: contentRange) {
                sawBlockDelimiter = true
                state.openFence = (opened.ch, opened.count)
                storage.addAttributes([
                    .font: theme.markerFont,
                    .foregroundColor: theme.syntaxColor,
                    .backgroundColor: theme.codeBlockBgColor,
                    .paragraphStyle: theme.codeBlockParagraphStyle,
                ], range: lineRange)
                if opened.infoRange.length > 0 {
                    storage.addAttribute(.foregroundColor, value: theme.accentTextColor, range: opened.infoRange)
                }
            } else if let mathOpener = parseMathBlockOpener(in: ns, lineRange: contentRange) {
                sawBlockDelimiter = true
                state.inMathBlock = true
                if revealLine {
                    storage.addAttributes([
                        .font: theme.mathFont,
                        .backgroundColor: theme.mathBgColor,
                    ], range: contentRange)
                    storage.addAttributes(theme.visibleSyntaxAttributes, range: mathOpener.delimiterRange)
                } else {
                    storage.addAttributes(theme.hiddenSyntaxAttributes, range: mathOpener.delimiterRange)
                    if mathOpener.remainderRange.length > 0 {
                        storage.addAttributes([
                            .font: theme.mathFont,
                            .backgroundColor: theme.mathBgColor,
                        ], range: mathOpener.remainderRange)
                    }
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

        return (range, sawBlockDelimiter)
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

        // Horizontal rule: ---, ***, ___ (requires >= 3 matching markers)
        if trimmedLen >= 3 && (firstChar == 45 || firstChar == 42 || firstChar == 95) { // '-', '*', '_'
            var allSame = true
            var markerCount = 0
            for i in firstNonSpace..<NSMaxRange(contentRange) {
                let c = ns.character(at: i)
                if c == firstChar {
                    markerCount += 1
                } else if c != 32 && c != 9 {
                    allSame = false
                    break
                }
            }
            if allSame && markerCount >= 3 {
                storage.addAttributes(theme.visibleSyntaxAttributes, range: contentRange)
                return
            }
        }

        // Single-line display math `$$...$$` (trimming trailing spaces/tabs)
        if trimmedLen >= 4 && firstChar == 36 && ns.character(at: firstNonSpace + 1) == 36 {
            let trimmedEnd = trimTrailingSpaces(in: ns, start: firstNonSpace, end: NSMaxRange(contentRange))
            let trimmedDisplayLen = trimmedEnd - firstNonSpace
            if trimmedDisplayLen >= 4,
               let closeLoc = findSequence(in: ns, from: firstNonSpace + 2, limit: trimmedEnd, first: 36, second: 36),
               closeLoc == trimmedEnd - 2
            {
                let openRange = NSRange(location: firstNonSpace, length: 2)
                let closeRange = NSRange(location: closeLoc, length: 2)
                let innerStart = firstNonSpace + 2
                let innerLen = closeLoc - innerStart

                if revealSyntax {
                    storage.addAttributes([
                        .font: theme.mathFont,
                        .backgroundColor: theme.mathBgColor,
                    ], range: NSRange(location: firstNonSpace, length: trimmedDisplayLen))
                    storage.addAttributes(theme.visibleSyntaxAttributes, range: openRange)
                    storage.addAttributes(theme.visibleSyntaxAttributes, range: closeRange)
                } else {
                    storage.addAttributes(theme.hiddenSyntaxAttributes, range: openRange)
                    if innerLen > 0 {
                        storage.addAttributes([
                            .font: theme.mathFont,
                            .backgroundColor: theme.mathBgColor,
                        ], range: NSRange(location: innerStart, length: innerLen))
                    }
                    storage.addAttributes(theme.hiddenSyntaxAttributes, range: closeRange)
                }
                return
            }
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
                let headingItalicFont: UIFont = hashes == 1 ? theme.h1ItalicFont : (hashes == 2 ? theme.h2ItalicFont : theme.h3ItalicFont)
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
                        boldFont: headingFont,
                        italicFont: headingItalicFont,
                        boldItalicFont: headingItalicFont,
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
                    boldFont: theme.boldItalicFont,
                    italicFont: theme.italicFont,
                    boldItalicFont: theme.boldItalicFont,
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
                    boldFont: theme.boldFont,
                    italicFont: theme.italicFont,
                    boldItalicFont: theme.boldItalicFont,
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
                        boldFont: theme.boldFont,
                        italicFont: theme.italicFont,
                        boldItalicFont: theme.boldItalicFont,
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
            boldFont: theme.boldFont,
            italicFont: theme.italicFont,
            boldItalicFont: theme.boldItalicFont,
            revealSyntax: revealSyntax
        )
    }

    // MARK: - Inline Styling Scanner (Zero Regex, O(line))

    private static func styleInline(
        range: NSRange,
        in ns: NSString,
        storage: NSMutableAttributedString,
        theme: MarkdownEditorTheme,
        boldFont: UIFont,
        italicFont: UIFont,
        boldItalicFont: UIFont,
        revealSyntax: Bool
    ) {
        let end = NSMaxRange(range)
        let markerAttrs = revealSyntax ? theme.visibleSyntaxAttributes : theme.hiddenSyntaxAttributes
        var i = range.location

        // O(L) worst-case memoization state (zero heap allocations on common lines)
        var noClosingMathParen = false
        var failedTickMask: UInt64 = 0
        var failedLargeTickCounts: Set<Int>? = nil
        var noClosingCloze = false
        var noDoubleDollarClose = false
        var cachedSingleDollarClose = -1 // -1 = unknown, Int.max = none left
        var cachedCloseBracket = -1      // -1 = unknown, Int.max = none left
        var noClosingParen = false
        var noTripleStar = false
        var noDoubleStar = false
        var noSingleStar = false
        var noDoubleTilde = false

        while i < end {
            let ch = ns.character(at: i)

            // Backslash escape
            if ch == 92 { // '\'
                if i + 1 < end {
                    let next = ns.character(at: i + 1)
                    // Anki inline math `\(...\)`
                    if next == 40 && !noClosingMathParen {
                        if let close = findSequence(in: ns, from: i + 2, limit: end, first: 92, second: 41) {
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
                        } else {
                            noClosingMathParen = true
                        }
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
                let alreadyFailed: Bool
                if tickCount < 64 {
                    alreadyFailed = (failedTickMask & (1 << UInt64(tickCount))) != 0
                } else {
                    alreadyFailed = failedLargeTickCounts?.contains(tickCount) ?? false
                }
                if !alreadyFailed {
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
                    } else if tickCount < 64 {
                        failedTickMask |= (1 << UInt64(tickCount))
                    } else {
                        if failedLargeTickCounts == nil { failedLargeTickCounts = [] }
                        failedLargeTickCounts?.insert(tickCount)
                    }
                }
                i = scan
                continue
            }

            // 2. Cloze deletion: {{c1::answer}} or {{c1::answer::hint}}
            if !noClosingCloze && ch == 123 && i + 5 < end && ns.character(at: i + 1) == 123 { // '{{'
                let cChar = ns.character(at: i + 2)
                if cChar == 99 || cChar == 67 { // 'c' or 'C'
                    switch matchClozeWithStatus(in: ns, from: i, limit: end) {
                    case .matched(let cloze):
                        if revealSyntax {
                            storage.addAttribute(.backgroundColor, value: theme.clozeBgColor, range: cloze.fullRange)
                            storage.addAttributes(theme.visibleSyntaxAttributes, range: cloze.openRange)
                            storage.addAttributes([
                                .font: boldFont,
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
                                .font: boldFont,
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
                    case .noCloserAnywhere:
                        noClosingCloze = true
                    case .noMatch:
                        break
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
                    let closeLoc: Int?
                    if isDouble {
                        if noDoubleDollarClose {
                            closeLoc = nil
                        } else if let found = findSequence(in: ns, from: bodyStart, limit: end, first: 36, second: 36) {
                            closeLoc = found
                        } else {
                            noDoubleDollarClose = true
                            closeLoc = nil
                        }
                    } else {
                        if cachedSingleDollarClose < bodyStart {
                            cachedSingleDollarClose = findSingleDollarClose(in: ns, from: bodyStart, limit: end) ?? Int.max
                        }
                        closeLoc = cachedSingleDollarClose < end ? cachedSingleDollarClose : nil
                    }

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
            if (ch == 33 || ch == 91) && !noClosingParen && cachedCloseBracket != Int.max { // '!' or '['
                let isImage = ch == 33
                let bracketStart = isImage ? i + 1 : i
                if bracketStart < end && ns.character(at: bracketStart) == 91,
                   let link = matchLinkCached(
                       in: ns,
                       from: i,
                       bracketStart: bracketStart,
                       limit: end,
                       cachedCloseBracket: &cachedCloseBracket,
                       noClosingParen: &noClosingParen
                   )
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
                    if !noTripleStar {
                        if let close = findTripleChar(in: ns, from: i + 3, limit: end, ch: 42), close > i + 3 {
                            storage.addAttributes(markerAttrs, range: NSRange(location: i, length: 3))
                            storage.addAttribute(.font, value: boldItalicFont, range: NSRange(location: i + 3, length: close - (i + 3)))
                            storage.addAttributes(markerAttrs, range: NSRange(location: close, length: 3))
                            i = close + 3
                            continue
                        } else {
                            noTripleStar = true
                        }
                    }
                } else if i + 1 < end && ns.character(at: i + 1) == 42 {
                    if !noDoubleStar {
                        if let close = findSequence(in: ns, from: i + 2, limit: end, first: 42, second: 42), close > i + 2 {
                            let innerRange = NSRange(location: i + 2, length: close - (i + 2))
                            storage.addAttributes(markerAttrs, range: NSRange(location: i, length: 2))
                            storage.addAttribute(.font, value: boldFont, range: innerRange)
                            storage.addAttributes(markerAttrs, range: NSRange(location: close, length: 2))
                            i = close + 2
                            continue
                        } else {
                            noDoubleStar = true
                        }
                    }
                } else if i + 1 < end && ns.character(at: i + 1) != 32 {
                    if !noSingleStar {
                        if let close = findSingleDelimiter(in: ns, from: i + 1, limit: end, ch: 42), close > i + 1 {
                            let innerRange = NSRange(location: i + 1, length: close - (i + 1))
                            storage.addAttributes(markerAttrs, range: NSRange(location: i, length: 1))
                            storage.addAttribute(.font, value: italicFont, range: innerRange)
                            storage.addAttributes(markerAttrs, range: NSRange(location: close, length: 1))
                            i = close + 1
                            continue
                        } else {
                            noSingleStar = true
                        }
                    }
                }
            }

            // 7. Strikethrough `~~...~~`
            if !noDoubleTilde && ch == 126 && i + 1 < end && ns.character(at: i + 1) == 126 { // '~~'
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
                } else {
                    noDoubleTilde = true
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

    internal struct ClozeMatch {
        let fullRange: NSRange
        let openRange: NSRange
        let answerRange: NSRange
        let hintSeparatorRange: NSRange?
        let hintTextRange: NSRange?
        let closeRange: NSRange
    }

    private enum ClozeMatchResult {
        case matched(ClozeMatch)
        case noCloserAnywhere
        case noMatch
    }

    internal static func matchCloze(in ns: NSString, from start: Int, limit: Int) -> ClozeMatch? {
        if case .matched(let match) = matchClozeWithStatus(in: ns, from: start, limit: limit) {
            return match
        }
        return nil
    }

    private static func matchClozeWithStatus(in ns: NSString, from start: Int, limit: Int) -> ClozeMatchResult {
        // Expect `{{c<digits>::...}}`
        var idx = start + 3
        let numStart = idx
        while idx < limit && ns.character(at: idx) >= 48 && ns.character(at: idx) <= 57 {
            idx += 1
        }
        guard idx > numStart, idx + 1 < limit, ns.character(at: idx) == 58, ns.character(at: idx + 1) == 58 else {
            return .noMatch
        }
        let bodyStart = idx + 2
        let openRange = NSRange(location: start, length: bodyStart - start)

        var depth = 0
        var hintSep: Int? = nil
        var sawAnyDoubleCloseBrace = false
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
                if j + 1 < limit && ns.character(at: j + 1) == 125 {
                    sawAnyDoubleCloseBrace = true
                    if depth == 0 {
                        let closeRange = NSRange(location: j, length: 2)
                        let fullRange = NSRange(location: start, length: (j + 2) - start)
                        if let sep = hintSep {
                            let sepRange = NSRange(location: sep, length: 2)
                            let textStart = sep + 2
                            let textRange = NSRange(location: textStart, length: max(0, j - textStart))
                            return .matched(ClozeMatch(
                                fullRange: fullRange,
                                openRange: openRange,
                                answerRange: NSRange(location: bodyStart, length: sep - bodyStart),
                                hintSeparatorRange: sepRange,
                                hintTextRange: textRange,
                                closeRange: closeRange
                            ))
                        }
                        return .matched(ClozeMatch(
                            fullRange: fullRange,
                            openRange: openRange,
                            answerRange: NSRange(location: bodyStart, length: j - bodyStart),
                            hintSeparatorRange: nil,
                            hintTextRange: nil,
                            closeRange: closeRange
                        ))
                    }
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
        return sawAnyDoubleCloseBrace ? .noMatch : .noCloserAnywhere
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
        var cachedClose = -1
        var noParen = false
        return matchLinkCached(
            in: ns,
            from: start,
            bracketStart: bracketStart,
            limit: limit,
            cachedCloseBracket: &cachedClose,
            noClosingParen: &noParen
        )
    }

    private static func matchLinkCached(
        in ns: NSString,
        from start: Int,
        bracketStart: Int,
        limit: Int,
        cachedCloseBracket: inout Int,
        noClosingParen: inout Bool
    ) -> LinkMatch? {
        let searchStart = bracketStart + 1
        if cachedCloseBracket < searchStart {
            var j = searchStart
            var found = Int.max
            while j < limit {
                let c = ns.character(at: j)
                if c == 92 && j + 1 < limit { j += 2; continue }
                if c == 93 { found = j; break } // ']'
                j += 1
            }
            cachedCloseBracket = found
        }
        let cb = cachedCloseBracket
        guard cb < limit, cb + 2 < limit, ns.character(at: cb + 1) == 40 else { return nil } // '('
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
        noClosingParen = true
        return nil
    }

    internal static func trimTrailingNewlines(_ range: NSRange, in ns: NSString) -> NSRange {
        var end = NSMaxRange(range)
        while end > range.location {
            let c = ns.character(at: end - 1)
            if c == 10 || c == 13 || c == 0x2028 || c == 0x2029 {
                end -= 1
            } else {
                break
            }
        }
        return NSRange(location: range.location, length: end - range.location)
    }

    private static func trimTrailingSpaces(in ns: NSString, start: Int, end: Int) -> Int {
        var cursor = end
        while cursor > start {
            let c = ns.character(at: cursor - 1)
            if c == 32 || c == 9 {
                cursor -= 1
            } else {
                break
            }
        }
        return cursor
    }

    private static func skipLeadingSpaces(in ns: NSString, range: NSRange) -> Int {
        var idx = range.location
        let end = NSMaxRange(range)
        while idx < end && (ns.character(at: idx) == 32 || ns.character(at: idx) == 9) {
            idx += 1
        }
        return idx
    }

    private static func parseMathBlockOpener(
        in ns: NSString,
        lineRange: NSRange
    ) -> (delimiterRange: NSRange, remainderRange: NSRange)? {
        let end = NSMaxRange(lineRange)
        let firstNonSpace = skipLeadingSpaces(in: ns, range: lineRange)
        guard firstNonSpace + 1 < end,
              ns.character(at: firstNonSpace) == 36,
              ns.character(at: firstNonSpace + 1) == 36
        else {
            return nil
        }
        let bodyStart = firstNonSpace + 2
        // If there is a closing `$$` on the same line, it is single-line or inline math, not a multi-line opener.
        if findSequence(in: ns, from: bodyStart, limit: end, first: 36, second: 36) != nil {
            return nil
        }
        return (
            delimiterRange: NSRange(location: firstNonSpace, length: 2),
            remainderRange: NSRange(location: bodyStart, length: end - bodyStart)
        )
    }

    private static func parseMathBlockCloser(in ns: NSString, lineRange: NSRange) -> NSRange? {
        let end = NSMaxRange(lineRange)
        let trimmedEnd = trimTrailingSpaces(in: ns, start: lineRange.location, end: end)
        guard trimmedEnd - lineRange.location >= 2,
              ns.character(at: trimmedEnd - 2) == 36,
              ns.character(at: trimmedEnd - 1) == 36
        else {
            return nil
        }
        return NSRange(location: trimmedEnd - 2, length: 2)
    }

    private static func lineIsBlockDelimiterCandidate(in ns: NSString, lineRange: NSRange) -> Bool {
        guard lineRange.length > 0 else { return false }
        if parseFenceOpener(in: ns, lineRange: lineRange) != nil { return true }
        if isFenceCloser(in: ns, lineRange: lineRange, ch: 96, minCount: 3) { return true }
        if isFenceCloser(in: ns, lineRange: lineRange, ch: 126, minCount: 3) { return true }
        let start = lineRange.location
        let end = NSMaxRange(lineRange)
        if end - start >= 2 {
            var i = start
            while i + 1 < end {
                if ns.character(at: i) == 36 && ns.character(at: i + 1) == 36 {
                    return true
                }
                i += 1
            }
        }
        return false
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

    private static func updateBlockState(
        in ns: NSString,
        lineRange: NSRange,
        state: inout BlockState
    ) {
        if let current = state.openFence {
            if isFenceCloser(in: ns, lineRange: lineRange, ch: current.ch, minCount: current.count) {
                state.openFence = nil
            }
        } else if state.inMathBlock {
            if parseMathBlockCloser(in: ns, lineRange: lineRange) != nil {
                state.inMathBlock = false
            }
        } else if let opened = parseFenceOpener(in: ns, lineRange: lineRange) {
            state.openFence = (opened.ch, opened.count)
        } else if parseMathBlockOpener(in: ns, lineRange: lineRange) != nil {
            state.inMathBlock = true
        }
    }

    internal static func findExactTicks(in ns: NSString, from start: Int, limit: Int, count: Int) -> Int? {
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

    internal static func findSequence(in ns: NSString, from start: Int, limit: Int, first: unichar, second: unichar) -> Int? {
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

    internal static func findTripleChar(in ns: NSString, from start: Int, limit: Int, ch: unichar) -> Int? {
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

    internal static func findSingleDelimiter(in ns: NSString, from start: Int, limit: Int, ch: unichar) -> Int? {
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

    internal static func findSingleDollarClose(in ns: NSString, from start: Int, limit: Int) -> Int? {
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

    /// Active IME composition flag synced from `PlaceholderTextView` (`setMarkedText`/`unmarkText`).
    /// While `true`, `processEditing()` skips re-styling so UIKit's marked-text attributes are
    /// never wiped; transitioning back to `false` immediately flushes deferred paragraph styling.
    var isComposingMarkedText: Bool = false {
        didSet {
            if oldValue && !isComposingMarkedText && markedTextRange == nil {
                flushDeferredCompositionStylingIfNeeded()
            }
        }
    }

    /// Active IME marked range in UTF-16 offsets (optional direct sync from `PlaceholderTextView`).
    var markedTextRange: NSRange? = nil {
        didSet {
            if oldValue != nil && markedTextRange == nil && !isComposingMarkedText {
                flushDeferredCompositionStylingIfNeeded()
            }
        }
    }

    private var deferredStyleRange: NSRange? = nil
    private var deferredStyleToEOF: Bool = false
    private var pendingEditTouchedBlockDelimiter: Bool = false
    private var documentMayHaveBlockDelimiters: Bool = false

    private var isIMECompositionActive: Bool {
        isComposingMarkedText || markedTextRange != nil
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

        // Inspect pre-edit affected paragraph(s) BEFORE mutation so deleting/backspacing/cutting/
        // undoing a code fence (` ``` ` / `~~~`) or math block (`$$`) expands `dirtyRange` to EOF.
        let preNS = backingStore.string as NSString
        if preNS.length > 0 {
            let clampedLoc = max(0, min(range.location, preNS.length))
            let clampedLen = max(0, min(range.length, preNS.length - clampedLoc))
            let preSafe = NSRange(location: clampedLoc, length: clampedLen)
            var preCheck = preNS.paragraphRange(for: preSafe)
            // If deletion includes the line terminator, include the following line too (joining lines
            // can destroy a fence or `$$` on the next line).
            if clampedLen > 0 && NSMaxRange(preSafe) == NSMaxRange(preCheck) && NSMaxRange(preCheck) < preNS.length {
                let nextPara = preNS.paragraphRange(for: NSRange(location: NSMaxRange(preCheck), length: 0))
                preCheck = NSUnionRange(preCheck, nextPara)
            }
            if MarkdownLiveStyler.rangeHasBlockDelimiter(in: preNS, range: preCheck) {
                pendingEditTouchedBlockDelimiter = true
            }
        }

        backingStore.replaceCharacters(in: range, with: str)

        let postNS = backingStore.string as NSString
        let strLen = (str as NSString).length
        if postNS.length == 0 {
            documentMayHaveBlockDelimiters = false
        } else {
            let clampedLoc = max(0, min(range.location, postNS.length))
            let clampedLen = max(0, min(strLen, postNS.length - clampedLoc))
            let postSafe = NSRange(location: clampedLoc, length: clampedLen)
            var postCheck = postNS.paragraphRange(for: postSafe)
            if clampedLen > 0 && NSMaxRange(postSafe) == NSMaxRange(postCheck) && NSMaxRange(postCheck) < postNS.length {
                let nextPara = postNS.paragraphRange(for: NSRange(location: NSMaxRange(postCheck), length: 0))
                postCheck = NSUnionRange(postCheck, nextPara)
            }
            if MarkdownLiveStyler.rangeHasBlockDelimiter(in: postNS, range: postCheck) {
                pendingEditTouchedBlockDelimiter = true
                documentMayHaveBlockDelimiters = true
            }
        }

        edited(.editedCharacters, range: range, changeInLength: strLen - range.length)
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
            let touchedBlockDelimiter = pendingEditTouchedBlockDelimiter
            pendingEditTouchedBlockDelimiter = false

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

            if totalLen == 0 {
                deferredStyleRange = nil
                deferredStyleToEOF = false
                documentMayHaveBlockDelimiters = false
            } else if isLiveStylingEnabled {
                let dirty = MarkdownLiveStyler.dirtyRange(
                    for: editedRange,
                    in: ns,
                    previousTextTouchedBlockDelimiter: touchedBlockDelimiter
                )
                if isIMECompositionActive {
                    recordDeferredStyleRange(dirty, expandToEOF: touchedBlockDelimiter, totalLen: totalLen)
                } else {
                    let effectiveReveal: NSRange? = hidesInactiveSyntax
                        ? activeRevealRange
                        : NSRange(location: 0, length: totalLen)
                    let result = MarkdownLiveStyler.styleRangeInternal(
                        dirty,
                        in: backingStore,
                        theme: theme,
                        activeRevealRange: effectiveReveal,
                        mayHaveBlockDelimiters: documentMayHaveBlockDelimiters || touchedBlockDelimiter
                    )
                    if result.styledRange.location == 0 && NSMaxRange(result.styledRange) == totalLen {
                        documentMayHaveBlockDelimiters = result.sawBlockDelimiter
                    } else if result.sawBlockDelimiter {
                        documentMayHaveBlockDelimiters = true
                    }
                    edited(.editedAttributes, range: result.styledRange, changeInLength: 0)
                }
            }
        }
        super.processEditing()
    }

    private func recordDeferredStyleRange(_ dirty: NSRange, expandToEOF: Bool, totalLen: Int) {
        if expandToEOF {
            deferredStyleToEOF = true
        }
        guard totalLen > 0 else {
            deferredStyleRange = nil
            deferredStyleToEOF = false
            return
        }
        if let existing = deferredStyleRange {
            let delta = changeInLength
            let editStart = editedRange.location
            let oldEditLen = max(0, editedRange.length - delta)
            let oldEditEnd = editStart + oldEditLen
            var loc = existing.location
            var end = NSMaxRange(existing)
            if oldEditEnd <= loc {
                loc = max(0, loc + delta)
                end = max(loc, end + delta)
            } else if editStart < end {
                loc = min(loc, editStart)
                end = max(end + delta, NSMaxRange(editedRange))
            }
            let clampedLoc = max(0, min(loc, totalLen))
            let clampedEnd = max(clampedLoc, min(end, totalLen))
            let adjusted = NSRange(location: clampedLoc, length: clampedEnd - clampedLoc)
            deferredStyleRange = NSUnionRange(adjusted, dirty)
        } else {
            deferredStyleRange = dirty
        }
    }

    /// Flushes any paragraph re-styling that was deferred while IME marked text was active.
    func flushDeferredCompositionStylingIfNeeded() {
        guard !isIMECompositionActive else { return }
        guard deferredStyleRange != nil || deferredStyleToEOF else { return }
        let target = deferredStyleRange
        let toEOF = deferredStyleToEOF
        deferredStyleRange = nil
        deferredStyleToEOF = false

        let ns = backingStore.string as NSString
        let totalLen = ns.length
        guard isLiveStylingEnabled, totalLen > 0 else { return }

        let styleTarget: NSRange
        if let target {
            let safeLoc = max(0, min(target.location, totalLen))
            if toEOF {
                styleTarget = NSRange(location: safeLoc, length: totalLen - safeLoc)
            } else {
                let safeLen = max(0, min(target.length, totalLen - safeLoc))
                styleTarget = NSRange(location: safeLoc, length: safeLen)
            }
        } else {
            styleTarget = NSRange(location: 0, length: totalLen)
        }

        beginEditing()
        let effectiveReveal: NSRange? = hidesInactiveSyntax
            ? activeRevealRange
            : NSRange(location: 0, length: totalLen)
        let result = MarkdownLiveStyler.styleRangeInternal(
            styleTarget,
            in: backingStore,
            theme: theme,
            activeRevealRange: effectiveReveal,
            mayHaveBlockDelimiters: documentMayHaveBlockDelimiters || toEOF
        )
        if result.styledRange.location == 0 && NSMaxRange(result.styledRange) == totalLen {
            documentMayHaveBlockDelimiters = result.sawBlockDelimiter
        } else if result.sawBlockDelimiter {
            documentMayHaveBlockDelimiters = true
        }
        if result.styledRange.length > 0 {
            edited(.editedAttributes, range: result.styledRange, changeInLength: 0)
        }
        endEditing()
    }

    /// Returns `true` if `range` is currently revealed (syntax visible) under Bear-style hiding.
    func isRangeRevealed(_ range: NSRange) -> Bool {
        guard hidesInactiveSyntax else { return true }
        guard let current = activeRevealRange else { return false }
        if range.length == 0 {
            return range.location >= current.location && range.location < NSMaxRange(current)
        }
        return NSIntersectionRange(current, range).length > 0
    }

    /// Incrementally updates the Bear 2–style revealed paragraph range, re-styling ONLY the old
    /// and new paragraphs inside `beginEditing()`/`endEditing()` without mutating `backingStore.string`
    /// or touching `undoManager`. Returns `true` if `activeRevealRange` changed.
    @discardableResult
    func updateActiveRevealRange(_ nextRange: NSRange?) -> Bool {
        guard !isIMECompositionActive else { return false }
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
            let result = MarkdownLiveStyler.styleRangeInternal(
                target,
                in: backingStore,
                theme: theme,
                activeRevealRange: normalizedNext,
                mayHaveBlockDelimiters: documentMayHaveBlockDelimiters
            )
            if result.styledRange.length > 0 {
                edited(.editedAttributes, range: result.styledRange, changeInLength: 0)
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
        guard len > 0 else {
            documentMayHaveBlockDelimiters = false
            deferredStyleRange = nil
            deferredStyleToEOF = false
            return
        }
        if isIMECompositionActive {
            deferredStyleRange = NSRange(location: 0, length: len)
            deferredStyleToEOF = true
            return
        }
        beginEditing()
        if isLiveStylingEnabled {
            let full = NSRange(location: 0, length: len)
            let effectiveReveal: NSRange? = hidesInactiveSyntax ? activeRevealRange : full
            let result = MarkdownLiveStyler.styleRangeInternal(
                full,
                in: backingStore,
                theme: theme,
                activeRevealRange: effectiveReveal,
                mayHaveBlockDelimiters: true
            )
            documentMayHaveBlockDelimiters = result.sawBlockDelimiter
            edited(.editedAttributes, range: result.styledRange, changeInLength: 0)
        }
        endEditing()
    }
}
