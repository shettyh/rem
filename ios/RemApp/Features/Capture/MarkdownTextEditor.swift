import Observation
import SwiftUI
import UIKit

enum MarkdownFormatAction {
    case bold
    case italic
    case strikethrough
    case inlineCode
    case codeBlock
    case bulletList
    case orderedList
    case blockquote
    case heading(level: Int)
    case inlineMath
    case mathBlock
    case link
    case furigana
    case cloze(index: UInt32)
    case clozeWithHint(index: UInt32)
}

struct MarkdownFormatResult: Equatable {
    let text: String
    let selectedRange: NSRange
}

struct MarkdownEditPatch: Equatable {
    let replaceRange: NSRange
    let replacement: String
    let nextSelectedRange: NSRange
    let isPlaceholderSelection: Bool
}

struct MarkdownActiveMarks: OptionSet, Equatable {
    let rawValue: Int

    static let bold = MarkdownActiveMarks(rawValue: 1 << 0)
    static let italic = MarkdownActiveMarks(rawValue: 1 << 1)
    static let inlineCode = MarkdownActiveMarks(rawValue: 1 << 2)
    static let codeBlock = MarkdownActiveMarks(rawValue: 1 << 3)
    static let bulletList = MarkdownActiveMarks(rawValue: 1 << 4)
    static let orderedList = MarkdownActiveMarks(rawValue: 1 << 5)
    static let blockquote = MarkdownActiveMarks(rawValue: 1 << 6)
    static let heading = MarkdownActiveMarks(rawValue: 1 << 7)
    static let strikethrough = MarkdownActiveMarks(rawValue: 1 << 8)
    static let inlineMath = MarkdownActiveMarks(rawValue: 1 << 9)
    static let cloze = MarkdownActiveMarks(rawValue: 1 << 10)
}

/// Pure, selection-aware Markdown formatter with toggle-off support and smart newline
/// continuation for lists and blockquotes.
enum MarkdownFormatter {
    static func safeComposedRange(in ns: NSString, for selectedRange: NSRange) -> NSRange {
        let clampedLoc = max(0, min(selectedRange.location, ns.length))
        let clampedLen = max(0, min(selectedRange.length, ns.length - clampedLoc))
        guard ns.length > 0 else { return NSRange(location: 0, length: 0) }
        if clampedLen == 0 {
            guard clampedLoc < ns.length else { return NSRange(location: ns.length, length: 0) }
            let seq = ns.rangeOfComposedCharacterSequence(at: clampedLoc)
            if clampedLoc > seq.location && clampedLoc < NSMaxRange(seq) {
                return NSRange(location: NSMaxRange(seq), length: 0)
            }
            return NSRange(location: clampedLoc, length: 0)
        }
        return ns.rangeOfComposedCharacterSequences(for: NSRange(location: clampedLoc, length: clampedLen))
    }

    static func editPatch(
        for action: MarkdownFormatAction,
        to text: String,
        selectedRange: NSRange
    ) -> MarkdownEditPatch {
        let ns = text as NSString
        let safeRange = safeComposedRange(in: ns, for: selectedRange)
        let clampedLoc = safeRange.location
        let clampedLen = safeRange.length
        let selected = ns.substring(with: safeRange)
        let hasSelection = clampedLen > 0

        switch action {
        case .bold:
            return toggleInlineWrapper(
                delimiter: "**",
                placeholder: "text",
                in: ns,
                safeRange: safeRange,
                selected: selected
            )

        case .italic:
            return toggleInlineWrapper(
                delimiter: "*",
                placeholder: "text",
                in: ns,
                safeRange: safeRange,
                selected: selected,
                avoidDoubledDelimiter: true
            )

        case .strikethrough:
            return toggleInlineWrapper(
                delimiter: "~~",
                placeholder: "text",
                in: ns,
                safeRange: safeRange,
                selected: selected
            )

        case .inlineCode:
            return toggleInlineWrapper(
                delimiter: "`",
                placeholder: "code",
                in: ns,
                safeRange: safeRange,
                selected: selected
            )

        case .codeBlock:
            let needsLeadingNewline = clampedLoc > 0
                && !isLineBreakChar(ns.character(at: clampedLoc - 1))
            let prefix = needsLeadingNewline ? "\n```\n" : "```\n"
            let replacement = "\(prefix)\(selected)\n```\n"
            let cursorLoc = clampedLoc + (prefix as NSString).length + (selected as NSString).length
            return MarkdownEditPatch(
                replaceRange: safeRange,
                replacement: replacement,
                nextSelectedRange: NSRange(location: cursorLoc, length: 0),
                isPlaceholderSelection: false
            )

        case .bulletList:
            return toggleLinePrefix(
                kind: .bullet,
                in: ns,
                safeRange: safeRange,
                selected: selected,
                hasSelection: hasSelection
            )

        case .orderedList:
            return toggleLinePrefix(
                kind: .ordered,
                in: ns,
                safeRange: safeRange,
                selected: selected,
                hasSelection: hasSelection
            )

        case .blockquote:
            return toggleLinePrefix(
                kind: .blockquote,
                in: ns,
                safeRange: safeRange,
                selected: selected,
                hasSelection: hasSelection
            )

        case .heading(let level):
            return toggleHeading(level: level, in: ns, safeRange: safeRange, selected: selected, hasSelection: hasSelection)

        case .inlineMath:
            return toggleInlineWrapper(
                delimiter: "$",
                placeholder: "x^2",
                in: ns,
                safeRange: safeRange,
                selected: selected
            )

        case .mathBlock:
            let needsLeadingNewline = clampedLoc > 0
                && !isLineBreakChar(ns.character(at: clampedLoc - 1))
            let prefix = needsLeadingNewline ? "\n$$\n" : "$$\n"
            let inner = hasSelection ? selected : "E = mc^2"
            let replacement = "\(prefix)\(inner)\n$$\n"
            let isPlaceholder = !hasSelection
            let nextRange = hasSelection
                ? NSRange(location: clampedLoc + (replacement as NSString).length, length: 0)
                : NSRange(location: clampedLoc + (prefix as NSString).length, length: (inner as NSString).length)
            return MarkdownEditPatch(
                replaceRange: safeRange,
                replacement: replacement,
                nextSelectedRange: nextRange,
                isPlaceholderSelection: isPlaceholder
            )

        case .link:
            if hasSelection {
                let prefix = "[\(selected)]("
                let urlPlaceholder = "https://"
                let replacement = "\(prefix)\(urlPlaceholder))"
                return MarkdownEditPatch(
                    replaceRange: safeRange,
                    replacement: replacement,
                    nextSelectedRange: NSRange(
                        location: clampedLoc + (prefix as NSString).length,
                        length: (urlPlaceholder as NSString).length
                    ),
                    isPlaceholderSelection: true
                )
            } else {
                let labelPlaceholder = "link"
                let replacement = "[\(labelPlaceholder)](https://)"
                return MarkdownEditPatch(
                    replaceRange: safeRange,
                    replacement: replacement,
                    nextSelectedRange: NSRange(location: clampedLoc + 1, length: (labelPlaceholder as NSString).length),
                    isPlaceholderSelection: true
                )
            }

        case .furigana:
            if hasSelection {
                let prefix = "{\(selected)|"
                let readingPlaceholder = "reading"
                let replacement = "\(prefix)\(readingPlaceholder)}"
                return MarkdownEditPatch(
                    replaceRange: safeRange,
                    replacement: replacement,
                    nextSelectedRange: NSRange(
                        location: clampedLoc + (prefix as NSString).length,
                        length: (readingPlaceholder as NSString).length
                    ),
                    isPlaceholderSelection: true
                )
            } else {
                let basePlaceholder = "漢字"
                let replacement = "{\(basePlaceholder)|かんじ}"
                return MarkdownEditPatch(
                    replaceRange: safeRange,
                    replacement: replacement,
                    nextSelectedRange: NSRange(location: clampedLoc + 1, length: (basePlaceholder as NSString).length),
                    isPlaceholderSelection: true
                )
            }

        case .cloze(let index):
            let prefix = "{{c\(index)::"
            let inner = hasSelection ? selected : "answer"
            let replacement = "\(prefix)\(inner)}}"
            let isPlaceholder = !hasSelection
            let nextRange = hasSelection
                ? NSRange(location: clampedLoc + (replacement as NSString).length, length: 0)
                : NSRange(location: clampedLoc + (prefix as NSString).length, length: (inner as NSString).length)
            return MarkdownEditPatch(
                replaceRange: safeRange,
                replacement: replacement,
                nextSelectedRange: nextRange,
                isPlaceholderSelection: isPlaceholder
            )

        case .clozeWithHint(let index):
            if hasSelection {
                let prefix = "{{c\(index)::\(selected)::"
                let hintPlaceholder = "hint"
                let replacement = "\(prefix)\(hintPlaceholder)}}"
                return MarkdownEditPatch(
                    replaceRange: safeRange,
                    replacement: replacement,
                    nextSelectedRange: NSRange(
                        location: clampedLoc + (prefix as NSString).length,
                        length: (hintPlaceholder as NSString).length
                    ),
                    isPlaceholderSelection: true
                )
            } else {
                let prefix = "{{c\(index)::"
                let answerPlaceholder = "answer"
                let replacement = "\(prefix)\(answerPlaceholder)::hint}}"
                return MarkdownEditPatch(
                    replaceRange: safeRange,
                    replacement: replacement,
                    nextSelectedRange: NSRange(
                        location: clampedLoc + (prefix as NSString).length,
                        length: (answerPlaceholder as NSString).length
                    ),
                    isPlaceholderSelection: true
                )
            }
        }
    }

    static func apply(
        _ action: MarkdownFormatAction,
        to text: String,
        selectedRange: NSRange
    ) -> MarkdownFormatResult {
        let ns = text as NSString
        let patch = editPatch(for: action, to: text, selectedRange: selectedRange)
        let updated = ns.replacingCharacters(in: patch.replaceRange, with: patch.replacement)
        return MarkdownFormatResult(text: updated, selectedRange: patch.nextSelectedRange)
    }

    // MARK: - Smart Newline Continuation (Lists & Blockquotes)

    /// Returns a smart edit patch when pressing Return inside a bullet list, numbered list, or
    /// blockquote: continues the prefix (auto-incrementing ordered lists), or clears an empty
    /// item marker to exit the list cleanly. Returns `nil` for regular paragraphs and inside
    /// fenced code blocks.
    static func smartNewlinePatch(in text: String, at selectedRange: NSRange) -> MarkdownEditPatch? {
        guard selectedRange.length == 0 else { return nil }
        let ns = text as NSString
        let safe = safeComposedRange(in: ns, for: selectedRange)
        let loc = safe.location
        let lineRange = ns.lineRange(for: NSRange(location: loc, length: 0))
        let linePrefixLen = loc - lineRange.location
        guard linePrefixLen > 0 else { return nil }

        // Never fire smart list/blockquote continuation inside fenced code blocks.
        if MarkdownLiveStyler.blockState(before: lineRange.location, in: ns).inCodeFence {
            return nil
        }

        let contentRange = MarkdownLiveStyler.trimTrailingNewlines(lineRange, in: ns)
        let fullLineBody = ns.substring(with: contentRange)
        let beforeCaret = ns.substring(with: NSRange(location: lineRange.location, length: linePrefixLen))
        let leadingSpaces = String(beforeCaret.prefix(while: { $0 == " " || $0 == "\t" }))
        let afterIndent = String(beforeCaret.dropFirst(leadingSpaces.count))
        let fullAfterIndent = String(fullLineBody.dropFirst(leadingSpaces.count))

        // 1. Bullet list (`- `, `* `, `+ `)
        if afterIndent.hasPrefix("- ") || afterIndent.hasPrefix("* ") || afterIndent.hasPrefix("+ ") {
            let marker = String(afterIndent.prefix(2))
            let fullRest = String(fullAfterIndent.dropFirst(2))
            if fullRest.trimmingCharacters(in: .whitespaces).isEmpty {
                // Empty bullet (entire line after marker is whitespace) -> remove marker to exit list
                let clearRange = NSRange(location: lineRange.location, length: contentRange.length)
                return MarkdownEditPatch(
                    replaceRange: clearRange,
                    replacement: "",
                    nextSelectedRange: NSRange(location: lineRange.location, length: 0),
                    isPlaceholderSelection: false
                )
            }
            let insertion = "\n\(leadingSpaces)\(marker)"
            return MarkdownEditPatch(
                replaceRange: safe,
                replacement: insertion,
                nextSelectedRange: NSRange(location: loc + (insertion as NSString).length, length: 0),
                isPlaceholderSelection: false
            )
        }

        // 2. Ordered list (`1. `, `2. `, ...)
        if let dotIdx = afterIndent.firstIndex(of: ".") {
            let digits = afterIndent[..<dotIdx]
            let afterDot = afterIndent.index(after: dotIdx)
            if !digits.isEmpty,
               digits.allSatisfy(\.isNumber),
               afterDot < afterIndent.endIndex,
               afterIndent[afterDot] == " ",
               let number = Int(digits)
            {
                let markerCharCount = digits.count + 2 // "<digits>. "
                let fullRest = String(fullAfterIndent.dropFirst(markerCharCount))
                if fullRest.trimmingCharacters(in: .whitespaces).isEmpty {
                    let clearRange = NSRange(location: lineRange.location, length: contentRange.length)
                    return MarkdownEditPatch(
                        replaceRange: clearRange,
                        replacement: "",
                        nextSelectedRange: NSRange(location: lineRange.location, length: 0),
                        isPlaceholderSelection: false
                    )
                }
                let (nextNumber, overflow) = number.addingReportingOverflow(1)
                guard !overflow else { return nil }
                let insertion = "\n\(leadingSpaces)\(nextNumber). "
                return MarkdownEditPatch(
                    replaceRange: safe,
                    replacement: insertion,
                    nextSelectedRange: NSRange(location: loc + (insertion as NSString).length, length: 0),
                    isPlaceholderSelection: false
                )
            }
        }

        // 3. Blockquote (`> `)
        if afterIndent.hasPrefix("> ") || afterIndent == ">" {
            let fullRest: String
            if fullAfterIndent.hasPrefix("> ") {
                fullRest = String(fullAfterIndent.dropFirst(2))
            } else if fullAfterIndent.hasPrefix(">") {
                fullRest = String(fullAfterIndent.dropFirst(1))
            } else {
                fullRest = ""
            }
            if fullRest.trimmingCharacters(in: .whitespaces).isEmpty {
                let clearRange = NSRange(location: lineRange.location, length: contentRange.length)
                return MarkdownEditPatch(
                    replaceRange: clearRange,
                    replacement: "",
                    nextSelectedRange: NSRange(location: lineRange.location, length: 0),
                    isPlaceholderSelection: false
                )
            }
            let insertion = "\n\(leadingSpaces)> "
            return MarkdownEditPatch(
                replaceRange: safe,
                replacement: insertion,
                nextSelectedRange: NSRange(location: loc + (insertion as NSString).length, length: 0),
                isPlaceholderSelection: false
            )
        }

        return nil
    }

    // MARK: - Fast O(line) Active Marks Detection

    static func activeMarks(in text: String, at selectedRange: NSRange) -> MarkdownActiveMarks {
        let ns = text as NSString
        guard ns.length > 0 else { return [] }
        let safe = safeComposedRange(in: ns, for: selectedRange)
        var marks: MarkdownActiveMarks = []

        // Block-level check on current line (aligned with MarkdownLiveStyler fence & math block rules)
        let lineRange = ns.lineRange(for: NSRange(location: safe.location, length: 0))
        let blockState = MarkdownLiveStyler.blockState(before: lineRange.location, in: ns)
        if blockState.inCodeFence {
            // Inside a fenced code block: suppress Markdown block & inline marks
            return [.codeBlock]
        }
        if blockState.inMathBlock {
            return []
        }

        let contentRange = MarkdownLiveStyler.trimTrailingNewlines(lineRange, in: ns)
        let lineBody = ns.substring(with: contentRange)
        let lineNS = lineBody as NSString
        let trimmedLine = lineBody.trimmingCharacters(in: .whitespaces)

        if trimmedLine.hasPrefix("- ") || trimmedLine.hasPrefix("* ") || trimmedLine.hasPrefix("+ ") {
            marks.insert(.bulletList)
        } else if let dotIdx = trimmedLine.firstIndex(of: "."),
                  !trimmedLine[..<dotIdx].isEmpty,
                  trimmedLine[..<dotIdx].allSatisfy(\.isNumber),
                  trimmedLine.index(after: dotIdx) < trimmedLine.endIndex,
                  trimmedLine[trimmedLine.index(after: dotIdx)] == " "
        {
            marks.insert(.orderedList)
        }

        if trimmedLine.hasPrefix("> ") || trimmedLine == ">" {
            marks.insert(.blockquote)
        }

        if trimmedLine.hasPrefix("#") {
            let hashes = trimmedLine.prefix(while: { $0 == "#" }).count
            if (1...6).contains(hashes),
               trimmedLine.dropFirst(hashes).first == " "
            {
                marks.insert(.heading)
            }
        }

        let relOffset = max(0, min(safe.location - contentRange.location, lineNS.length))
        let relEnd = max(relOffset, min(relOffset + safe.length, lineNS.length))
        let isCaret = (relOffset == relEnd)

        // Scan inline code & inline math spans on `lineNS` using the exact same rules as
        // `MarkdownLiveStyler` so inline code suppresses other marks and `$5 and $10` is not math.
        var codeSpans: [NSRange] = []
        var mathSpans: [NSRange] = []
        var clozeSpans: [NSRange] = []
        var scanIdx = 0
        let lineLen = lineNS.length

        while scanIdx < lineLen {
            let c = lineNS.character(at: scanIdx)

            // Backslash escape & `\(...\)` inline math
            if c == 92 { // '\'
                if scanIdx + 1 < lineLen {
                    if lineNS.character(at: scanIdx + 1) == 40,
                       let close = MarkdownLiveStyler.findSequence(in: lineNS, from: scanIdx + 2, limit: lineLen, first: 92, second: 41)
                    {
                        let span = NSRange(location: scanIdx, length: (close + 2) - scanIdx)
                        mathSpans.append(span)
                        let innerStart = scanIdx + 2
                        let innerEnd = close
                        if isCaret {
                            if relOffset >= innerStart && relOffset <= innerEnd { marks.insert(.inlineMath) }
                        } else if relOffset >= span.location && relEnd <= NSMaxRange(span) {
                            marks.insert(.inlineMath)
                        }
                        scanIdx = close + 2
                        continue
                    }
                    scanIdx += 2
                    continue
                }
                scanIdx += 1
                continue
            }

            // Inline code span `` `...` ``
            if c == 96 { // '`'
                var tickCount = 0
                var s = scanIdx
                while s < lineLen && lineNS.character(at: s) == 96 {
                    tickCount += 1
                    s += 1
                }
                if let closeStart = MarkdownLiveStyler.findExactTicks(in: lineNS, from: s, limit: lineLen, count: tickCount) {
                    let closeEnd = closeStart + tickCount
                    let span = NSRange(location: scanIdx, length: closeEnd - scanIdx)
                    codeSpans.append(span)
                    if isCaret {
                        if relOffset >= s && relOffset <= closeStart {
                            marks.insert(.inlineCode)
                        }
                    } else if relOffset >= span.location && relEnd <= closeEnd {
                        marks.insert(.inlineCode)
                    }
                    scanIdx = closeEnd
                    continue
                }
                scanIdx = s
                continue
            }

            // Inline math `$...$` or `$$...$$`
            if c == 36 { // '$'
                let isDouble = (scanIdx + 1 < lineLen && lineNS.character(at: scanIdx + 1) == 36)
                let delimLen = isDouble ? 2 : 1
                let bodyStart = scanIdx + delimLen
                if bodyStart < lineLen {
                    let closeLoc = isDouble
                        ? MarkdownLiveStyler.findSequence(in: lineNS, from: bodyStart, limit: lineLen, first: 36, second: 36)
                        : MarkdownLiveStyler.findSingleDollarClose(in: lineNS, from: bodyStart, limit: lineLen)
                    if let closeLoc, closeLoc > bodyStart {
                        let firstBody = lineNS.character(at: bodyStart)
                        let lastBody = lineNS.character(at: closeLoc - 1)
                        let looksLikeCurrency = !isDouble && (firstBody == 32 || lastBody == 32)
                        if !looksLikeCurrency {
                            let fullEnd = closeLoc + delimLen
                            let span = NSRange(location: scanIdx, length: fullEnd - scanIdx)
                            mathSpans.append(span)
                            if isCaret {
                                if relOffset >= bodyStart && relOffset <= closeLoc {
                                    marks.insert(.inlineMath)
                                }
                            } else if relOffset >= span.location && relEnd <= fullEnd {
                                marks.insert(.inlineMath)
                            }
                            scanIdx = fullEnd
                            continue
                        }
                    }
                }
            }

            // Cloze `{{cN::...}}`
            if c == 123 && scanIdx + 5 < lineLen && lineNS.character(at: scanIdx + 1) == 123 {
                let cChar = lineNS.character(at: scanIdx + 2)
                if (cChar == 99 || cChar == 67),
                   let cloze = MarkdownLiveStyler.matchCloze(in: lineNS, from: scanIdx, limit: lineLen)
                {
                    clozeSpans.append(cloze.fullRange)
                    let innerStart = NSMaxRange(cloze.openRange)
                    let innerEnd = cloze.closeRange.location
                    if isCaret {
                        if relOffset >= innerStart && relOffset <= innerEnd {
                            marks.insert(.cloze)
                        }
                    } else if relOffset >= cloze.fullRange.location && relEnd <= NSMaxRange(cloze.fullRange) {
                        marks.insert(.cloze)
                    }
                    scanIdx = NSMaxRange(cloze.fullRange)
                    continue
                }
            }

            scanIdx += 1
        }

        // Inside inline code, suppress bold/italic/strikethrough/math/cloze marks.
        if marks.contains(.inlineCode) {
            return marks
        }

        // Mask inline code and math spans with spaces of identical UTF-16 length so delimiters
        // inside code/math (e.g. `` `a*b` `` or `$2*3$`) never pollute bold/italic/strike parity.
        let maskedNS: NSString
        if codeSpans.isEmpty && mathSpans.isEmpty {
            maskedNS = lineNS
        } else {
            let mutable = NSMutableString(string: lineBody)
            for span in codeSpans {
                mutable.replaceCharacters(in: span, with: String(repeating: " ", count: span.length))
            }
            for span in mathSpans {
                mutable.replaceCharacters(in: span, with: String(repeating: " ", count: span.length))
            }
            maskedNS = mutable
        }

        let beforeInLine = maskedNS.substring(to: relOffset)
        let afterInLine = maskedNS.substring(from: relEnd)

        let boldBefore = occurrences(of: "**", in: beforeInLine)
        let boldAfter = occurrences(of: "**", in: afterInLine)
        if boldBefore % 2 == 1 && boldAfter >= 1 {
            marks.insert(.bold)
        }

        let strippedBefore = beforeInLine.replacingOccurrences(of: "**", with: "")
        let strippedAfter = afterInLine.replacingOccurrences(of: "**", with: "")
        let italicBefore = strippedBefore.filter { $0 == "*" }.count
        let italicAfter = strippedAfter.filter { $0 == "*" }.count
        if italicBefore % 2 == 1 && italicAfter >= 1 {
            marks.insert(.italic)
        }

        let strikeBefore = occurrences(of: "~~", in: beforeInLine)
        let strikeAfter = occurrences(of: "~~", in: afterInLine)
        if strikeBefore % 2 == 1 && strikeAfter >= 1 {
            marks.insert(.strikethrough)
        }

        // Full-token selection detection (e.g. user selected `**word**`, `*word*`, `***word***`, `~~word~~`)
        if !isCaret {
            let selectedMasked = maskedNS.substring(with: NSRange(location: relOffset, length: relEnd - relOffset))
            let selNS = selectedMasked as NSString
            let selLen = selNS.length
            if selLen >= 6 && selectedMasked.hasPrefix("***") && selectedMasked.hasSuffix("***"),
               MarkdownLiveStyler.findTripleChar(in: selNS, from: 3, limit: selLen, ch: 42) == selLen - 3
            {
                marks.insert(.bold)
                marks.insert(.italic)
            } else if selLen >= 4 && selectedMasked.hasPrefix("**") && selectedMasked.hasSuffix("**"),
                      MarkdownLiveStyler.findSequence(in: selNS, from: 2, limit: selLen, first: 42, second: 42) == selLen - 2
            {
                marks.insert(.bold)
            } else if selLen >= 2 && selectedMasked.hasPrefix("*") && selectedMasked.hasSuffix("*") && !selectedMasked.hasPrefix("**"),
                      MarkdownLiveStyler.findSingleDelimiter(in: selNS, from: 1, limit: selLen, ch: 42) == selLen - 1
            {
                marks.insert(.italic)
            }

            if selLen >= 4 && selectedMasked.hasPrefix("~~") && selectedMasked.hasSuffix("~~"),
               MarkdownLiveStyler.findSequence(in: selNS, from: 2, limit: selLen, first: 126, second: 126) == selLen - 2
            {
                marks.insert(.strikethrough)
            }
        }

        // Fallback cloze detection when selection starts inside an unclosed or partial match
        if !marks.contains(.cloze) && clozeSpans.isEmpty {
            if let lastOpen = beforeInLine.range(of: "{{c", options: [.backwards, .caseInsensitive]) {
                let afterOpen = beforeInLine[lastOpen.upperBound...]
                if !afterOpen.contains("}}") && afterInLine.contains("}}") {
                    marks.insert(.cloze)
                }
            }
        }

        return marks
    }

    /// Removes `![](asset:<hash>)`, `![...](asset:<hash>)`, and `[...](asset:<hash>)` lines cleanly.
    static func removeAssetReference(hash: String, from text: String) -> String {
        let pattern = "\\n?!?\\[[^\\]]*\\]\\(asset:\(NSRegularExpression.escapedPattern(for: hash))\\)\\n?"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        let stripped = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "\n")
        return stripped.trimmingCharacters(in: .newlines)
    }

    // MARK: - Private Toggle Helpers

    private static func toggleInlineWrapper(
        delimiter: String,
        placeholder: String,
        in ns: NSString,
        safeRange: NSRange,
        selected: String,
        avoidDoubledDelimiter: Bool = false
    ) -> MarkdownEditPatch {
        let dLen = (delimiter as NSString).length
        let clampedLoc = safeRange.location
        let clampedLen = safeRange.length
        let hasSelection = clampedLen > 0
        let delimChar: unichar? = dLen == 1 ? (delimiter as NSString).character(at: 0) : nil

        if hasSelection {
            // Case 1: Selection itself includes surrounding delimiters (e.g. `**word**` or `***word***`)
            if clampedLen >= dLen * 2,
               selected.hasPrefix(delimiter),
               selected.hasSuffix(delimiter)
            {
                let shouldStrip: Bool
                if avoidDoubledDelimiter, let dc = delimChar {
                    let selNS = selected as NSString
                    var leadRun = 0
                    while leadRun < selNS.length && selNS.character(at: leadRun) == dc {
                        leadRun += 1
                    }
                    var trailRun = 0
                    while trailRun < selNS.length && selNS.character(at: selNS.length - 1 - trailRun) == dc {
                        trailRun += 1
                    }
                    // Strip single `*` iff both runs are odd (e.g. `*word*` or `***word***`),
                    // leaving `**word**` intact so Italic can stack onto Bold.
                    shouldStrip = (leadRun % 2 == 1) && (trailRun % 2 == 1) && (leadRun + trailRun < selNS.length)
                } else {
                    shouldStrip = true
                }
                if shouldStrip {
                    let inner = String(selected.dropFirst(delimiter.count).dropLast(delimiter.count))
                    return MarkdownEditPatch(
                        replaceRange: safeRange,
                        replacement: inner,
                        nextSelectedRange: NSRange(location: clampedLoc, length: (inner as NSString).length),
                        isPlaceholderSelection: false
                    )
                }
            }

            // Case 2: Selection is immediately surrounded by delimiters outside `safeRange`
            if clampedLoc >= dLen && NSMaxRange(safeRange) + dLen <= ns.length {
                let before = ns.substring(with: NSRange(location: clampedLoc - dLen, length: dLen))
                let after = ns.substring(with: NSRange(location: NSMaxRange(safeRange), length: dLen))
                var surroundingMatches = (before == delimiter && after == delimiter)
                if surroundingMatches && avoidDoubledDelimiter, let dc = delimChar {
                    var beforeRun = 0
                    var p = clampedLoc
                    while p > 0 && ns.character(at: p - 1) == dc {
                        beforeRun += 1
                        p -= 1
                    }
                    var afterRun = 0
                    var q = NSMaxRange(safeRange)
                    while q < ns.length && ns.character(at: q) == dc {
                        afterRun += 1
                        q += 1
                    }
                    // Odd runs on both sides: `*word*` (1,1) -> `word`, `***word***` (3,3) -> `**word**`,
                    // while `**word**` (2,2) stays false so Italic wraps to `***word***`.
                    surroundingMatches = (beforeRun % 2 == 1) && (afterRun % 2 == 1)
                }
                if surroundingMatches {
                    let expanded = NSRange(location: clampedLoc - dLen, length: clampedLen + dLen * 2)
                    return MarkdownEditPatch(
                        replaceRange: expanded,
                        replacement: selected,
                        nextSelectedRange: NSRange(location: expanded.location, length: clampedLen),
                        isPlaceholderSelection: false
                    )
                }
            }

            // Default: Wrap selection and keep the inner text selected so activeMarks stays active,
            // multi-attribute stacking (e.g. Bold + Italic -> ***Hello***) works, and tapping again toggles off.
            let replacement = "\(delimiter)\(selected)\(delimiter)"
            return MarkdownEditPatch(
                replaceRange: safeRange,
                replacement: replacement,
                nextSelectedRange: NSRange(location: clampedLoc + dLen, length: clampedLen),
                isPlaceholderSelection: false
            )
        } else {
            // Empty selection: insert delimiter + selected placeholder
            let replacement = "\(delimiter)\(placeholder)\(delimiter)"
            return MarkdownEditPatch(
                replaceRange: safeRange,
                replacement: replacement,
                nextSelectedRange: NSRange(location: clampedLoc + dLen, length: (placeholder as NSString).length),
                isPlaceholderSelection: true
            )
        }
    }

    private enum LinePrefixKind {
        case bullet
        case ordered
        case blockquote
    }

    private static func toggleLinePrefix(
        kind: LinePrefixKind,
        in ns: NSString,
        safeRange: NSRange,
        selected: String,
        hasSelection: Bool
    ) -> MarkdownEditPatch {
        let clampedLoc = safeRange.location
        if hasSelection {
            let needsLeadingNewline = clampedLoc > 0
                && !isLineBreakChar(ns.character(at: clampedLoc - 1))
            let lineSeparator = selected.contains("\r\n") ? "\r\n" : "\n"
            let lines = selected.components(separatedBy: lineSeparator)
            let allHavePrefix = lines.allSatisfy { lineHasPrefix($0, kind: kind) }
            let transformed: [String]
            if allHavePrefix {
                transformed = lines.map { stripLinePrefix($0, kind: kind) }
            } else {
                transformed = lines.enumerated().map { idx, line -> String in
                    if lineHasPrefix(line, kind: kind) { return line }
                    switch kind {
                    case .bullet: return "- \(line)"
                    case .ordered: return "\(idx + 1). \(line)"
                    case .blockquote: return "> \(line)"
                    }
                }
            }
            let replacement = (needsLeadingNewline && !allHavePrefix ? "\n" : "") + transformed.joined(separator: lineSeparator)
            return MarkdownEditPatch(
                replaceRange: safeRange,
                replacement: replacement,
                nextSelectedRange: NSRange(location: clampedLoc + (replacement as NSString).length, length: 0),
                isPlaceholderSelection: false
            )
        } else {
            // Inspect current line: if it already starts with this prefix, toggle it off!
            let lineRange = ns.lineRange(for: NSRange(location: clampedLoc, length: 0))
            let rawLine = ns.substring(with: lineRange) as NSString
            let (bodyNS, endingNS) = splitLineEndingUTF16(rawLine)
            let lineBody = bodyNS as String
            if lineHasPrefix(lineBody, kind: kind) {
                let stripped = stripLinePrefix(lineBody, kind: kind)
                let removedLen = bodyNS.length - (stripped as NSString).length
                let replacement = stripped + (endingNS as String)
                let nextLoc = max(lineRange.location, clampedLoc - removedLen)
                return MarkdownEditPatch(
                    replaceRange: lineRange,
                    replacement: replacement,
                    nextSelectedRange: NSRange(location: nextLoc, length: 0),
                    isPlaceholderSelection: false
                )
            }

            let needsLeadingNewline = clampedLoc > 0
                && !isLineBreakChar(ns.character(at: clampedLoc - 1))
            let prefix: String
            switch kind {
            case .bullet: prefix = "- "
            case .ordered: prefix = "1. "
            case .blockquote: prefix = "> "
            }
            let replacement = (needsLeadingNewline ? "\n" : "") + prefix
            return MarkdownEditPatch(
                replaceRange: safeRange,
                replacement: replacement,
                nextSelectedRange: NSRange(location: clampedLoc + (replacement as NSString).length, length: 0),
                isPlaceholderSelection: false
            )
        }
    }

    private static func toggleHeading(
        level: Int,
        in ns: NSString,
        safeRange: NSRange,
        selected: String,
        hasSelection: Bool
    ) -> MarkdownEditPatch {
        let clampedLoc = safeRange.location
        let isSingleLineSelection = !hasSelection || !containsLineBreak(selected as NSString)

        // `level <= 0`: Clear any existing H1–H6 prefix on the current line (or lines) in one undo step.
        if level <= 0 {
            guard ns.length > 0 else {
                return MarkdownEditPatch(
                    replaceRange: NSRange(location: clampedLoc, length: 0),
                    replacement: "",
                    nextSelectedRange: safeRange,
                    isPlaceholderSelection: false
                )
            }

            if isSingleLineSelection {
                let lineRange = ns.lineRange(for: NSRange(location: clampedLoc, length: 0))
                let contentRange = MarkdownLiveStyler.trimTrailingNewlines(lineRange, in: ns)
                if let existing = parseHeadingPrefix(in: ns, contentRange: contentRange) {
                    let removedLen = existing.prefixLen
                    let relStart = clampedLoc - lineRange.location
                    let relEnd = NSMaxRange(safeRange) - lineRange.location
                    let newRelStart = max(0, relStart - removedLen)
                    let newRelEnd = max(newRelStart, relEnd - removedLen)
                    return MarkdownEditPatch(
                        replaceRange: NSRange(location: lineRange.location, length: removedLen),
                        replacement: "",
                        nextSelectedRange: NSRange(location: lineRange.location + newRelStart, length: newRelEnd - newRelStart),
                        isPlaceholderSelection: false
                    )
                }
                return MarkdownEditPatch(
                    replaceRange: NSRange(location: clampedLoc, length: 0),
                    replacement: "",
                    nextSelectedRange: safeRange,
                    isPlaceholderSelection: false
                )
            } else {
                // Multi-line selection: clear any H1–H6 prefixes across covered lines in one step.
                let linesRange = ns.lineRange(for: safeRange)
                var result = ""
                var cursor = linesRange.location
                let linesEnd = NSMaxRange(linesRange)
                var totalRemoved = 0
                var firstLineRemoved = 0
                var isFirst = true
                while cursor < linesEnd {
                    let lr = ns.lineRange(for: NSRange(location: cursor, length: 0))
                    let cr = MarkdownLiveStyler.trimTrailingNewlines(lr, in: ns)
                    if let existing = parseHeadingPrefix(in: ns, contentRange: cr) {
                        let restRange = NSRange(location: lr.location + existing.prefixLen, length: lr.length - existing.prefixLen)
                        result += ns.substring(with: restRange)
                        totalRemoved += existing.prefixLen
                        if isFirst { firstLineRemoved = existing.prefixLen }
                    } else {
                        result += ns.substring(with: lr)
                    }
                    isFirst = false
                    let next = NSMaxRange(lr)
                    if next <= cursor { break }
                    cursor = next
                }
                guard totalRemoved > 0 else {
                    return MarkdownEditPatch(
                        replaceRange: NSRange(location: clampedLoc, length: 0),
                        replacement: "",
                        nextSelectedRange: safeRange,
                        isPlaceholderSelection: false
                    )
                }
                let newStart = max(linesRange.location, clampedLoc - firstLineRemoved)
                let newEnd = max(newStart, NSMaxRange(safeRange) - totalRemoved)
                return MarkdownEditPatch(
                    replaceRange: linesRange,
                    replacement: result,
                    nextSelectedRange: NSRange(location: newStart, length: newEnd - newStart),
                    isPlaceholderSelection: false
                )
            }
        }

        let clampedLevel = max(1, min(6, level))
        let hashes = String(repeating: "#", count: clampedLevel)
        let newPrefix = "\(hashes) "
        let newPrefixLen = clampedLevel + 1

        // Single-line (either caret or single-line selection): rewrite the line's heading prefix in-place.
        if isSingleLineSelection && ns.length > 0 {
            let lineRange = ns.lineRange(for: NSRange(location: clampedLoc, length: 0))
            let contentRange = MarkdownLiveStyler.trimTrailingNewlines(lineRange, in: ns)
            let existing = parseHeadingPrefix(in: ns, contentRange: contentRange)
            let lineHasText = contentRange.length > 0

            if existing != nil || hasSelection || lineHasText {
                let existingPrefixLen = existing?.prefixLen ?? 0
                let isToggleOff = (existing?.hashes == clampedLevel)
                let replacementPrefix = isToggleOff ? "" : newPrefix
                let replacementLen = isToggleOff ? 0 : newPrefixLen
                let delta = replacementLen - existingPrefixLen

                let relStart = clampedLoc - lineRange.location
                let relEnd = NSMaxRange(safeRange) - lineRange.location
                let mappedStart = relStart < existingPrefixLen ? replacementLen : relStart + delta
                let mappedEnd = relEnd < existingPrefixLen ? replacementLen : relEnd + delta
                let nextRange = NSRange(
                    location: lineRange.location + max(0, mappedStart),
                    length: max(0, mappedEnd - mappedStart)
                )
                return MarkdownEditPatch(
                    replaceRange: NSRange(location: lineRange.location, length: existingPrefixLen),
                    replacement: replacementPrefix,
                    nextSelectedRange: nextRange,
                    isPlaceholderSelection: false
                )
            }
        }

        let needsLeadingNewline = clampedLoc > 0
            && !isLineBreakChar(ns.character(at: clampedLoc - 1))
        let prefix = (needsLeadingNewline ? "\n" : "") + newPrefix
        if hasSelection {
            let replacement = "\(prefix)\(selected)"
            return MarkdownEditPatch(
                replaceRange: safeRange,
                replacement: replacement,
                nextSelectedRange: NSRange(location: clampedLoc + (replacement as NSString).length, length: 0),
                isPlaceholderSelection: false
            )
        } else {
            let inner = "Heading"
            let replacement = "\(prefix)\(inner)"
            return MarkdownEditPatch(
                replaceRange: safeRange,
                replacement: replacement,
                nextSelectedRange: NSRange(location: clampedLoc + (prefix as NSString).length, length: (inner as NSString).length),
                isPlaceholderSelection: true
            )
        }
    }

    private static func parseHeadingPrefix(
        in ns: NSString,
        contentRange: NSRange
    ) -> (hashes: Int, prefixLen: Int)? {
        let start = contentRange.location
        let end = NSMaxRange(contentRange)
        guard start < end else { return nil }
        var idx = start
        while idx < end && (ns.character(at: idx) == 32 || ns.character(at: idx) == 9) {
            idx += 1
        }
        var hashes = 0
        while idx < end && ns.character(at: idx) == 35 && hashes < 6 {
            hashes += 1
            idx += 1
        }
        guard (1...6).contains(hashes), idx < end, ns.character(at: idx) == 32 else {
            return nil
        }
        return (hashes: hashes, prefixLen: (idx + 1) - start)
    }

    private static func isLineBreakChar(_ c: unichar) -> Bool {
        c == 10 || c == 13 || c == 0x2028 || c == 0x2029
    }

    private static func containsLineBreak(_ ns: NSString) -> Bool {
        let len = ns.length
        for i in 0..<len {
            if isLineBreakChar(ns.character(at: i)) {
                return true
            }
        }
        return false
    }

    private static func splitLineEndingUTF16(_ rawLine: NSString) -> (body: NSString, ending: NSString) {
        var end = rawLine.length
        if end >= 2 && rawLine.character(at: end - 2) == 13 && rawLine.character(at: end - 1) == 10 {
            end -= 2
        } else if end >= 1 && isLineBreakChar(rawLine.character(at: end - 1)) {
            end -= 1
        }
        return (rawLine.substring(to: end) as NSString, rawLine.substring(from: end) as NSString)
    }

    private static func lineHasPrefix(_ line: String, kind: LinePrefixKind) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        switch kind {
        case .bullet:
            return trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ")
        case .ordered:
            guard let dotIdx = trimmed.firstIndex(of: ".") else { return false }
            let digits = trimmed[..<dotIdx]
            let afterDot = trimmed.index(after: dotIdx)
            return !digits.isEmpty && digits.allSatisfy(\.isNumber) && afterDot < trimmed.endIndex && trimmed[afterDot] == " "
        case .blockquote:
            return trimmed.hasPrefix("> ") || trimmed == ">"
        }
    }

    private static func stripLinePrefix(_ line: String, kind: LinePrefixKind) -> String {
        let leading = String(line.prefix(while: { $0 == " " || $0 == "\t" }))
        let rest = String(line.dropFirst(leading.count))
        switch kind {
        case .bullet:
            if rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ") {
                return leading + String(rest.dropFirst(2))
            }
            return line
        case .ordered:
            if let dotIdx = rest.firstIndex(of: ".") {
                let afterDot = rest.index(after: dotIdx)
                if afterDot < rest.endIndex && rest[afterDot] == " " {
                    return leading + String(rest[rest.index(after: afterDot)...])
                }
            }
            return line
        case .blockquote:
            if rest.hasPrefix("> ") { return leading + String(rest.dropFirst(2)) }
            if rest == ">" { return leading }
            return line
        }
    }

    private static func occurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var searchRange = haystack.startIndex..<haystack.endIndex
        while let found = haystack.range(of: needle, range: searchRange) {
            count += 1
            searchRange = found.upperBound..<haystack.endIndex
        }
        return count
    }
}

// MARK: - Imperative Field Controller

/// Bridge allowing `QuickCaptureSheet` to focus/resign, undo/redo, insert at saved caret,
/// or format the active TextKit 2 `PlaceholderTextView` while preserving native `undoManager`.
@MainActor
@Observable
final class MarkdownFieldController {
    @ObservationIgnored weak var textView: UITextView?

    private(set) var canUndo: Bool = false
    private(set) var canRedo: Bool = false
    private(set) var lastSelectedRange: NSRange = NSRange(location: 0, length: 0)
    private(set) var isProgrammaticSelection: Bool = false
    private(set) var activeMarks: MarkdownActiveMarks = []

    @ObservationIgnored private var programmaticSelectionRange: NSRange? = nil
    @ObservationIgnored internal var isApplyingProgrammaticEdit: Bool = false
    @ObservationIgnored internal var onSelectionSync: ((NSRange) -> Void)?

    func focus() {
        textView?.becomeFirstResponder()
    }

    func blur() {
        textView?.resignFirstResponder()
    }

    /// Resets undo history, selection, active marks, and typing attributes when switching to a
    /// fresh document (e.g. Save & Add Another) without leaking previous card undo actions.
    func resetForNewDocument() {
        textView?.undoManager?.removeAllActions()
        programmaticSelectionRange = nil
        if isProgrammaticSelection { isProgrammaticSelection = false }
        let zeroRange = NSRange(location: 0, length: 0)
        if lastSelectedRange != zeroRange { lastSelectedRange = zeroRange }
        if !activeMarks.isEmpty { activeMarks = [] }
        if canUndo { canUndo = false }
        if canRedo { canRedo = false }
        if let ptv = textView as? PlaceholderTextView {
            ptv.resetTypingAttributesIfSafe()
        }
        onSelectionSync?(zeroRange)
    }

    func collapseSelectionToEnd() {
        programmaticSelectionRange = nil
        isProgrammaticSelection = false
        guard let tv = textView else { return }
        let len = ((tv.text ?? "") as NSString).length
        let endLoc = min(NSMaxRange(tv.selectedRange), len)
        let collapsed = NSRange(location: endLoc, length: 0)
        tv.selectedRange = collapsed
        lastSelectedRange = collapsed
        if let ptv = tv as? PlaceholderTextView {
            ptv.syncActiveRevealRange()
        }
        refreshActiveMarks(text: tv.text ?? "", range: collapsed)
        onSelectionSync?(collapsed)
    }

    func apply(_ action: MarkdownFormatAction, binding: Binding<String>) {
        guard let tv = textView else {
            let ns = binding.wrappedValue as NSString
            let patch = MarkdownFormatter.editPatch(
                for: action,
                to: binding.wrappedValue,
                selectedRange: lastSelectedRange
            )
            let updated = ns.replacingCharacters(in: patch.replaceRange, with: patch.replacement)
            binding.wrappedValue = updated
            lastSelectedRange = patch.nextSelectedRange
            programmaticSelectionRange = patch.isPlaceholderSelection ? patch.nextSelectedRange : nil
            isProgrammaticSelection = patch.isPlaceholderSelection
            refreshActiveMarks(text: updated, range: patch.nextSelectedRange)
            onSelectionSync?(patch.nextSelectedRange)
            return
        }

        if tv.markedTextRange != nil {
            tv.unmarkText()
        }

        let current = tv.text ?? ""
        let targetSelection = tv.isFirstResponder ? tv.selectedRange : lastSelectedRange
        let patch = MarkdownFormatter.editPatch(for: action, to: current, selectedRange: targetSelection)
        performUndoSafeReplace(
            on: tv,
            replaceRange: patch.replaceRange,
            replacement: patch.replacement,
            nextSelectedRange: patch.nextSelectedRange,
            isPlaceholderSelection: patch.isPlaceholderSelection,
            binding: binding
        )
    }

    /// Inserts arbitrary text (e.g., photo or audio markdown) at the saved caret even after a modal picker resigned focus.
    func insertTextAtSavedRange(_ insertion: String, binding: Binding<String>) {
        guard !insertion.isEmpty else { return }
        guard let tv = textView else {
            let ns = binding.wrappedValue as NSString
            let safe = MarkdownFormatter.safeComposedRange(in: ns, for: lastSelectedRange)
            let updated = ns.replacingCharacters(in: safe, with: insertion)
            let nextLoc = safe.location + (insertion as NSString).length
            let nextRange = NSRange(location: nextLoc, length: 0)
            binding.wrappedValue = updated
            lastSelectedRange = nextRange
            programmaticSelectionRange = nil
            isProgrammaticSelection = false
            refreshActiveMarks(text: updated, range: nextRange)
            onSelectionSync?(nextRange)
            return
        }

        if tv.markedTextRange != nil {
            tv.unmarkText()
        }

        let current = tv.text ?? ""
        let ns = current as NSString
        let targetSelection = tv.isFirstResponder ? tv.selectedRange : lastSelectedRange
        let safe = MarkdownFormatter.safeComposedRange(in: ns, for: targetSelection)
        let nextRange = NSRange(location: safe.location + (insertion as NSString).length, length: 0)
        performUndoSafeReplace(
            on: tv,
            replaceRange: safe,
            replacement: insertion,
            nextSelectedRange: nextRange,
            isPlaceholderSelection: false,
            binding: binding
        )
    }

    func applyPatch(_ patch: MarkdownEditPatch, on tv: UITextView, binding: Binding<String>) {
        performUndoSafeReplace(
            on: tv,
            replaceRange: patch.replaceRange,
            replacement: patch.replacement,
            nextSelectedRange: patch.nextSelectedRange,
            isPlaceholderSelection: patch.isPlaceholderSelection,
            binding: binding
        )
    }

    func undo(binding: Binding<String>) {
        guard let tv = textView, let um = tv.undoManager, um.canUndo else { return }
        let finalRange: NSRange
        do {
            isApplyingProgrammaticEdit = true
            defer { isApplyingProgrammaticEdit = false }
            um.undo()
            syncAfterUndoRedo(tv: tv, binding: binding)
            finalRange = tv.selectedRange
        }
        onSelectionSync?(finalRange)
    }

    func redo(binding: Binding<String>) {
        guard let tv = textView, let um = tv.undoManager, um.canRedo else { return }
        let finalRange: NSRange
        do {
            isApplyingProgrammaticEdit = true
            defer { isApplyingProgrammaticEdit = false }
            um.redo()
            syncAfterUndoRedo(tv: tv, binding: binding)
            finalRange = tv.selectedRange
        }
        onSelectionSync?(finalRange)
    }

    func refreshUndoState() {
        let nextUndo = textView?.undoManager?.canUndo ?? false
        let nextRedo = textView?.undoManager?.canRedo ?? false
        if canUndo != nextUndo { canUndo = nextUndo }
        if canRedo != nextRedo { canRedo = nextRedo }
    }

    func refreshActiveMarks(text: String, range: NSRange) {
        let next = MarkdownFormatter.activeMarks(in: text, at: range)
        if activeMarks != next {
            activeMarks = next
        }
    }

    internal func handleSelectionChanged(in textView: UITextView) {
        if let ptv = textView as? PlaceholderTextView {
            ptv.syncMarkedTextState()
            if textView.markedTextRange == nil {
                ptv.syncActiveRevealRange(
                    isFocused: textView.isFirstResponder,
                    allowLeadingMarkerSnap: !isApplyingProgrammaticEdit
                )
            }
            ptv.resetTypingAttributesIfSafe()
        }
        let range = textView.selectedRange
        if lastSelectedRange != range {
            lastSelectedRange = range
        }
        if let expected = programmaticSelectionRange {
            if range == expected {
                if !isProgrammaticSelection { isProgrammaticSelection = true }
            } else {
                programmaticSelectionRange = nil
                if isProgrammaticSelection { isProgrammaticSelection = false }
            }
        } else if isProgrammaticSelection {
            isProgrammaticSelection = false
        }
        refreshActiveMarks(text: textView.text ?? "", range: range)
    }

    internal func handleTextChanged(in textView: UITextView) {
        if !isApplyingProgrammaticEdit {
            programmaticSelectionRange = nil
            if isProgrammaticSelection { isProgrammaticSelection = false }
        }
        let range = textView.selectedRange
        if lastSelectedRange != range {
            lastSelectedRange = range
        }
        refreshUndoState()
        refreshActiveMarks(text: textView.text ?? "", range: range)
    }

    internal func needsDeferredExternalSync(for textView: UITextView, text: String, selection: NSRange) -> Bool {
        let nextUndo = textView.undoManager?.canUndo ?? false
        let nextRedo = textView.undoManager?.canRedo ?? false
        if canUndo != nextUndo || canRedo != nextRedo || lastSelectedRange != selection {
            return true
        }
        return activeMarks != MarkdownFormatter.activeMarks(in: text, at: selection)
    }

    internal func syncAfterExternalTextUpdate(in textView: UITextView) {
        let range = textView.selectedRange
        if lastSelectedRange != range {
            lastSelectedRange = range
        }
        programmaticSelectionRange = nil
        if isProgrammaticSelection { isProgrammaticSelection = false }
        refreshUndoState()
        refreshActiveMarks(text: textView.text ?? "", range: range)
        onSelectionSync?(range)
    }

    private func performUndoSafeReplace(
        on tv: UITextView,
        replaceRange: NSRange,
        replacement: String,
        nextSelectedRange: NSRange,
        isPlaceholderSelection: Bool,
        binding: Binding<String>
    ) {
        let finalRange: NSRange
        do {
            isApplyingProgrammaticEdit = true
            programmaticSelectionRange = isPlaceholderSelection ? nextSelectedRange : nil
            isProgrammaticSelection = isPlaceholderSelection
            defer { isApplyingProgrammaticEdit = false }

            let isNoOp = replaceRange.length == 0 && replacement.isEmpty
            if !isNoOp {
                if let start = tv.position(from: tv.beginningOfDocument, offset: replaceRange.location),
                   let end = tv.position(from: start, offset: replaceRange.length),
                   let uiRange = tv.textRange(from: start, to: end)
                {
                    tv.replace(uiRange, withText: replacement)
                } else {
                    let current = (tv.text ?? "") as NSString
                    tv.text = current.replacingCharacters(in: replaceRange, with: replacement)
                }
            }

            let updatedText = tv.text ?? ""
            let clampedNext = MarkdownFormatter.safeComposedRange(in: updatedText as NSString, for: nextSelectedRange)
            if tv.selectedRange != clampedNext {
                tv.selectedRange = clampedNext
            }
            if lastSelectedRange != clampedNext {
                lastSelectedRange = clampedNext
            }
            if isPlaceholderSelection {
                programmaticSelectionRange = clampedNext
            }

            if let ptv = tv as? PlaceholderTextView {
                ptv.updatePlaceholderVisibility()
                ptv.syncActiveRevealRange(invalidateHeight: false, allowLeadingMarkerSnap: false)
                ptv.resetTypingAttributesIfSafe()
                if !isNoOp {
                    ptv.invalidateHeightIfNeeded()
                }
            } else if !isNoOp {
                tv.invalidateIntrinsicContentSize()
            }

            // Sync binding synchronously while inside the edit guard so `updateUIView` sees
            // `uiView.text == text` and never assigns `uiView.text = text` (which wipes undoManager).
            if binding.wrappedValue != updatedText {
                binding.wrappedValue = updatedText
            }
            refreshUndoState()
            refreshActiveMarks(text: updatedText, range: clampedNext)
            finalRange = clampedNext
        }
        onSelectionSync?(finalRange)
    }

    private func syncAfterUndoRedo(tv: UITextView, binding: Binding<String>) {
        programmaticSelectionRange = nil
        isProgrammaticSelection = false
        let updatedText = tv.text ?? ""
        if let ptv = tv as? PlaceholderTextView {
            ptv.updatePlaceholderVisibility()
            ptv.syncActiveRevealRange(invalidateHeight: false, allowLeadingMarkerSnap: false)
            ptv.resetTypingAttributesIfSafe()
            ptv.invalidateHeightIfNeeded()
        } else {
            tv.invalidateIntrinsicContentSize()
        }
        if binding.wrappedValue != updatedText {
            binding.wrappedValue = updatedText
        }
        lastSelectedRange = tv.selectedRange
        refreshUndoState()
        refreshActiveMarks(text: updatedText, range: tv.selectedRange)
    }
}

// MARK: - Auto-Sizing TextKit 2 Rich Markdown View

/// Auto-sizing native TextKit 2 `UITextView` with live incremental Markdown/Cloze/Math/Code
/// styling, smart list continuation, height-delta throttling, and zero scroll conflict inside
/// SwiftUI `ScrollView`.
struct AutoSizingMarkdownTextView: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let font: UIFont
    let minHeight: CGFloat
    let controller: MarkdownFieldController
    var accessibilityIdentifier: String? = nil
    var accessibilityLabel: String? = nil
    let onFocusChange: (Bool) -> Void
    let onSelectionChange: (NSRange) -> Void

    private var basePointSize: CGFloat { font.pointSize }

    private var baseWeight: UIFont.Weight {
        let traits = font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]
        if let raw = traits?[.weight] as? CGFloat {
            return UIFont.Weight(rawValue: raw)
        }
        return .regular
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> PlaceholderTextView {
        let tv = PlaceholderTextView(basePointSize: basePointSize, baseFontWeight: baseWeight)
        tv.delegate = context.coordinator
        tv.backgroundColor = .clear
        tv.isScrollEnabled = false
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.adjustsFontForContentSizeCategory = true
        tv.tintColor = UIColor(RemColor.accent)
        // Clear UIKit's iPad shortcut bar groups so `RemUnifiedCapsuleToolbar` is the single control plane
        // without interfering with QuickType predictive suggestions.
        tv.inputAssistantItem.leadingBarButtonGroups = []
        tv.inputAssistantItem.trailingBarButtonGroups = []
        tv.placeholder = placeholder
        tv.placeholderColor = UIColor(RemColor.faint)
        tv.minHeight = minHeight
        tv.accessibilityIdentifier = accessibilityIdentifier
        if let accessibilityLabel {
            tv.accessibilityLabel = accessibilityLabel
        }
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.defaultHigh, for: .vertical)
        tv.text = text
        tv.updatePlaceholderVisibility()
        tv.resetTypingAttributesIfSafe()
        controller.textView = tv
        let coordinator = context.coordinator
        controller.onSelectionSync = { [weak coordinator] range in
            coordinator?.parent.onSelectionChange(range)
        }
        if controller.canUndo || controller.canRedo {
            Task { @MainActor [weak controller] in
                controller?.refreshUndoState()
            }
        }
        return tv
    }

    func updateUIView(_ uiView: PlaceholderTextView, context: Context) {
        context.coordinator.parent = self
        if controller.textView !== uiView {
            controller.textView = uiView
        }
        if controller.onSelectionSync == nil {
            let coordinator = context.coordinator
            controller.onSelectionSync = { [weak coordinator] range in
                coordinator?.parent.onSelectionChange(range)
            }
        }

        if uiView.text != text && !controller.isApplyingProgrammaticEdit {
            let previousSelection = uiView.selectedRange
            let clamped = MarkdownFormatter.safeComposedRange(in: text as NSString, for: previousSelection)
            do {
                controller.isApplyingProgrammaticEdit = true
                defer { controller.isApplyingProgrammaticEdit = false }
                uiView.text = text
                uiView.syncMarkedTextState()
                uiView.selectedRange = clamped
                uiView.syncActiveRevealRange(invalidateHeight: false, allowLeadingMarkerSnap: false)
                uiView.invalidateHeightIfNeeded(force: true)
            }
            if controller.needsDeferredExternalSync(for: uiView, text: text, selection: clamped) {
                Task { @MainActor [weak controller, weak uiView] in
                    guard let controller, let uiView else { return }
                    controller.syncAfterExternalTextUpdate(in: uiView)
                }
            }
        }

        uiView.configureTypographyIfNeeded(basePointSize: basePointSize, baseFontWeight: baseWeight)
        if uiView.placeholder != placeholder {
            uiView.placeholder = placeholder
            if (uiView.text ?? "").isEmpty {
                uiView.invalidateHeightIfNeeded(force: true)
            }
        }
        if abs(uiView.minHeight - minHeight) > 0.5 {
            uiView.minHeight = minHeight
            uiView.invalidateHeightIfNeeded(force: true)
        }
        if uiView.accessibilityIdentifier != accessibilityIdentifier {
            uiView.accessibilityIdentifier = accessibilityIdentifier
        }
        if let accessibilityLabel, uiView.accessibilityLabel != accessibilityLabel {
            uiView.accessibilityLabel = accessibilityLabel
        }
        uiView.updatePlaceholderVisibility()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PlaceholderTextView, context: Context) -> CGSize? {
        let fallbackWidth = uiView.bounds.width > 1
            ? uiView.bounds.width
            : (uiView.superview?.bounds.width ?? 320)
        let width = max(1, proposal.width ?? fallbackWidth)
        let measuredHeight = uiView.measuredHeight(forWidth: width)
        return CGSize(width: width, height: max(minHeight, ceil(measuredHeight)))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: AutoSizingMarkdownTextView

        init(parent: AutoSizingMarkdownTextView) {
            self.parent = parent
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            parent.controller.handleSelectionChanged(in: textView)
            parent.controller.refreshUndoState()
            parent.onFocusChange(true)
            parent.onSelectionChange(textView.selectedRange)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            // Preserve `controller.lastSelectedRange` across blur so modal pickers (e.g. PhotosPicker)
            // still insert at the last active caret position, while collapsing all Markdown syntax
            // into clean WYSIWYG mode.
            if let ptv = textView as? PlaceholderTextView {
                ptv.syncMarkedTextState()
                ptv.syncActiveRevealRange(isFocused: false)
            }
            parent.controller.refreshUndoState()
            parent.onFocusChange(false)
            parent.onSelectionChange(NSRange(location: 0, length: 0))
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            // Smart list & blockquote continuation on Enter (never interrupt IME composition)
            guard text == "\n",
                  range.length == 0,
                  textView.markedTextRange == nil,
                  !parent.controller.isApplyingProgrammaticEdit
            else {
                return true
            }
            let current = textView.text ?? ""
            guard let patch = MarkdownFormatter.smartNewlinePatch(in: current, at: range) else {
                return true
            }
            parent.controller.applyPatch(patch, on: textView, binding: parent.$text)
            return false
        }

        func textViewDidChange(_ textView: UITextView) {
            if let ptv = textView as? PlaceholderTextView {
                ptv.syncMarkedTextState()
                ptv.updatePlaceholderVisibility()
                if textView.markedTextRange == nil {
                    ptv.syncActiveRevealRange(
                        isFocused: textView.isFirstResponder,
                        invalidateHeight: false,
                        allowLeadingMarkerSnap: false
                    )
                }
                ptv.invalidateHeightIfNeeded()
            } else {
                textView.invalidateIntrinsicContentSize()
            }
            let updated = textView.text ?? ""
            if parent.text != updated {
                parent.text = updated
            }
            parent.controller.handleTextChanged(in: textView)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !parent.controller.isApplyingProgrammaticEdit else { return }
            parent.controller.handleSelectionChanged(in: textView)
            parent.onSelectionChange(textView.selectedRange)
        }
    }
}

// MARK: - TextKit 2 PlaceholderTextView

/// Native TextKit 2 `UITextView` backed by `RemMarkdownTextStorage` for live incremental
/// Markdown/Cloze/Math/Code styling, dynamic trait updates, and throttled intrinsic sizing.
final class PlaceholderTextView: UITextView {
    private let placeholderLabel = UILabel()
    let markdownStorage: RemMarkdownTextStorage?
    private let contentStorageRef: NSTextContentStorage?

    private var basePointSize: CGFloat
    private var baseFontWeight: UIFont.Weight
    private var lastMeasuredWidth: CGFloat = 0
    private var lastMeasuredHeight: CGFloat = 0
    private var isSyncingActiveRevealRange: Bool = false

    var minHeight: CGFloat = 44

    /// Exposes whether the view is actively using TextKit 2 (`NSTextLayoutManager`) without fallback.
    var usesTextKit2: Bool { textLayoutManager != nil }

    var placeholder: String = "" {
        didSet {
            placeholderLabel.text = placeholder
            setNeedsLayout()
        }
    }

    var placeholderColor: UIColor = .placeholderText {
        didSet {
            placeholderLabel.textColor = placeholderColor
        }
    }

    override var font: UIFont? {
        didSet {
            placeholderLabel.font = font
            setNeedsLayout()
        }
    }

    convenience init(basePointSize: CGFloat = 16, baseFontWeight: UIFont.Weight = .regular) {
        self.init(frame: .zero, basePointSize: basePointSize, baseFontWeight: baseFontWeight)
    }

    override convenience init(frame: CGRect, textContainer: NSTextContainer?) {
        if let textContainer {
            self.init(existingFrame: frame, textContainer: textContainer)
        } else {
            self.init(frame: frame, basePointSize: 16, baseFontWeight: .regular)
        }
    }

    private init(frame: CGRect, basePointSize: CGFloat, baseFontWeight: UIFont.Weight) {
        self.basePointSize = basePointSize
        self.baseFontWeight = baseFontWeight

        let initialTheme = MarkdownEditorTheme(
            basePointSize: basePointSize,
            baseWeight: baseFontWeight,
            traitCollection: UITraitCollection.current
        )
        let storage = RemMarkdownTextStorage(theme: initialTheme)
        let contentStorage = NSTextContentStorage()
        contentStorage.textStorage = storage
        let layoutManager = NSTextLayoutManager()
        contentStorage.addTextLayoutManager(layoutManager)
        let container = NSTextContainer(size: .zero)
        container.widthTracksTextView = true
        layoutManager.textContainer = container

        self.markdownStorage = storage
        self.contentStorageRef = contentStorage

        super.init(frame: frame, textContainer: container)
        commonInit(theme: initialTheme)
    }

    private init(existingFrame frame: CGRect, textContainer: NSTextContainer) {
        self.basePointSize = 16
        self.baseFontWeight = .regular
        self.markdownStorage = nil
        self.contentStorageRef = nil
        super.init(frame: frame, textContainer: textContainer)
        let initialTheme = MarkdownEditorTheme(
            basePointSize: basePointSize,
            baseWeight: baseFontWeight,
            traitCollection: UITraitCollection.current
        )
        commonInit(theme: initialTheme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func commonInit(theme: MarkdownEditorTheme) {
        placeholderLabel.numberOfLines = 0
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.font = theme.bodyFont
        placeholderLabel.textColor = UIColor(RemColor.faint)
        addSubview(placeholderLabel)

        font = theme.bodyFont
        textColor = theme.textColor
        typingAttributes = theme.baseAttributes

        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            UITraitPreferredContentSizeCategory.self,
            UITraitAccessibilityContrast.self,
            UITraitUserInterfaceLevel.self,
        ]) { (self: PlaceholderTextView, _) in
            self.refreshThemeForCurrentTraits()
        }
    }

    func configureTypographyIfNeeded(basePointSize: CGFloat, baseFontWeight: UIFont.Weight) {
        guard abs(self.basePointSize - basePointSize) > 0.1 || self.baseFontWeight != baseFontWeight else {
            return
        }
        self.basePointSize = basePointSize
        self.baseFontWeight = baseFontWeight
        refreshThemeForCurrentTraits()
    }

    func refreshThemeForCurrentTraits() {
        let nextKey = MarkdownEditorTheme.Key(
            basePointSize: basePointSize,
            baseWeight: baseFontWeight,
            traitCollection: traitCollection
        )
        if let storage = markdownStorage {
            if storage.theme.key == nextKey {
                // Theme key is unchanged (e.g. sheet window attach with matching traits): never
                // assign `self.font`/`self.textColor`, which would overwrite storage attributes
                // across the document and wipe live Markdown styling.
                placeholderLabel.font = storage.theme.bodyFont
                placeholderLabel.textColor = placeholderColor.resolvedColor(with: traitCollection)
                resetTypingAttributesIfSafe()
                return
            }

            let nextTheme = MarkdownEditorTheme(
                basePointSize: basePointSize,
                baseWeight: baseFontWeight,
                traitCollection: traitCollection
            )
            placeholderLabel.font = nextTheme.bodyFont
            placeholderLabel.textColor = placeholderColor.resolvedColor(with: traitCollection)
            // When storage is empty, update UITextView's base font/textColor cleanly in O(1);
            // when non-empty, let `storage.updateTheme(nextTheme)` perform a single full-document
            // styled pass without UIKit's `self.font`/`self.textColor` attribute wipe.
            if storage.length == 0 {
                font = nextTheme.bodyFont
                textColor = nextTheme.textColor
            }
            storage.updateTheme(nextTheme)
            resetTypingAttributesIfSafe()
            invalidateHeightIfNeeded(force: true)
        } else {
            let nextTheme = MarkdownEditorTheme(
                basePointSize: basePointSize,
                baseWeight: baseFontWeight,
                traitCollection: traitCollection
            )
            placeholderLabel.font = nextTheme.bodyFont
            placeholderLabel.textColor = placeholderColor.resolvedColor(with: traitCollection)
            font = nextTheme.bodyFont
            textColor = nextTheme.textColor
            invalidateHeightIfNeeded(force: true)
        }
    }

    /// Resets `typingAttributes` to clean base attributes whenever IME composition is not active,
    /// preventing newly typed text from inheriting dimmed Markdown syntax colors or heading sizes.
    func resetTypingAttributesIfSafe() {
        guard markedTextRange == nil, let theme = markdownStorage?.theme else { return }
        typingAttributes = theme.baseAttributes
    }

    // MARK: - IME Marked-Text Composition Tracking

    private func currentMarkedNSRange() -> NSRange? {
        guard let marked = markedTextRange else { return nil }
        let start = offset(from: beginningOfDocument, to: marked.start)
        let end = offset(from: beginningOfDocument, to: marked.end)
        guard start >= 0, end >= start else { return nil }
        return NSRange(location: start, length: end - start)
    }

    func syncMarkedTextState() {
        guard let storage = markdownStorage else { return }
        let current = currentMarkedNSRange()
        if storage.markedTextRange != current {
            storage.markedTextRange = current
        }
        let composing = (current != nil)
        if storage.isComposingMarkedText != composing {
            storage.isComposingMarkedText = composing
        }
    }

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        let willCompose = !(markedText?.isEmpty ?? true)
        if willCompose {
            markdownStorage?.isComposingMarkedText = true
        }
        super.setMarkedText(markedText, selectedRange: selectedRange)
        syncMarkedTextState()
        if markedTextRange == nil {
            syncActiveRevealRange(invalidateHeight: false, allowLeadingMarkerSnap: false)
            resetTypingAttributesIfSafe()
        }
    }

    override func setAttributedMarkedText(_ markedText: NSAttributedString?, selectedRange: NSRange) {
        let willCompose = (markedText?.length ?? 0) > 0
        if willCompose {
            markdownStorage?.isComposingMarkedText = true
        }
        super.setAttributedMarkedText(markedText, selectedRange: selectedRange)
        syncMarkedTextState()
        if markedTextRange == nil {
            syncActiveRevealRange(invalidateHeight: false, allowLeadingMarkerSnap: false)
            resetTypingAttributesIfSafe()
        }
    }

    override func unmarkText() {
        super.unmarkText()
        syncMarkedTextState()
        syncActiveRevealRange(allowLeadingMarkerSnap: false)
        resetTypingAttributesIfSafe()
    }

    override func insertText(_ text: String) {
        let wasComposing = markedTextRange != nil || (markdownStorage?.isComposingMarkedText ?? false)
        super.insertText(text)
        if wasComposing {
            syncMarkedTextState()
            if markedTextRange == nil {
                syncActiveRevealRange(invalidateHeight: false, allowLeadingMarkerSnap: false)
                resetTypingAttributesIfSafe()
            }
        }
    }

    @discardableResult
    override func becomeFirstResponder() -> Bool {
        let didBecome = super.becomeFirstResponder()
        if didBecome {
            syncActiveRevealRange(isFocused: true, allowLeadingMarkerSnap: true)
        }
        return didBecome
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let didResign = super.resignFirstResponder()
        if didResign {
            syncActiveRevealRange(isFocused: false, allowLeadingMarkerSnap: false)
        }
        return didResign
    }

    /// Synchronizes Bear 2–style caret-aware syntax hiding with the current focus and selection.
    /// Reveals syntax only on the paragraph(s) enclosing `selectedRange` while focused (skipping
    /// active IME composition), and collapses all markers to clean WYSIWYG when unfocused.
    func syncActiveRevealRange(
        isFocused: Bool? = nil,
        invalidateHeight: Bool = true,
        allowLeadingMarkerSnap: Bool = false
    ) {
        guard !isSyncingActiveRevealRange, let storage = markdownStorage else { return }
        isSyncingActiveRevealRange = true
        defer { isSyncingActiveRevealRange = false }

        let focused = isFocused ?? isFirstResponder
        guard focused else {
            if storage.updateActiveRevealRange(nil), invalidateHeight {
                invalidateHeightIfNeeded()
            }
            return
        }

        guard markedTextRange == nil, !storage.isComposingMarkedText else { return }
        let ns = (text ?? "") as NSString
        let currentSelection = selectedRange
        let targetRange: NSRange
        if ns.length == 0 {
            targetRange = NSRange(location: 0, length: 0)
        } else {
            let safe = MarkdownFormatter.safeComposedRange(in: ns, for: currentSelection)
            targetRange = ns.paragraphRange(for: safe)
        }

        let wasLineCollapsed = storage.hidesInactiveSyntax
            && storage.isLiveStylingEnabled
            && ns.length > 0
            && !storage.isRangeRevealed(targetRange)

        let didChangeReveal = storage.updateActiveRevealRange(targetRange)

        // When tapping at the visual start of a previously-collapsed line starting with a
        // Bear-style hidden syntax marker (`## `, `**`, `{{c1::`), advance the caret cleanly
        // past the leading marker so editing starts on the content without corrupting syntax.
        // Already-revealed lines are never adjusted, keeping arrow-key syntax editing intact.
        if allowLeadingMarkerSnap && wasLineCollapsed && currentSelection.length == 0 && ns.length > 0 {
            let safeLoc = max(0, min(currentSelection.location, ns.length))
            let lineRange = ns.lineRange(for: NSRange(location: safeLoc, length: 0))
            let blockState = MarkdownLiveStyler.blockState(before: lineRange.location, in: ns)
            if !blockState.inCodeFence && !blockState.inMathBlock {
                let contentRange = MarkdownLiveStyler.trimTrailingNewlines(lineRange, in: ns)
                let markerLen = MarkdownLiveStyler.leadingCollapsedMarkerLength(in: ns, contentRange: contentRange)
                if markerLen > 0 && safeLoc >= contentRange.location && safeLoc < contentRange.location + markerLen {
                    let targetLoc = min(contentRange.location + markerLen, ns.length)
                    selectedRange = NSRange(location: targetLoc, length: 0)
                }
            }
        }

        if didChangeReveal && invalidateHeight {
            invalidateHeightIfNeeded()
        }
    }

    private func computeHeight(forWidth width: CGFloat) -> CGFloat {
        let clampedWidth = max(1, width)
        let target = CGSize(width: clampedWidth, height: .greatestFiniteMagnitude)
        var measured = sizeThatFits(target).height
        if (text ?? "").isEmpty, !placeholder.isEmpty {
            let insetWidth = max(1, clampedWidth - textContainerInset.left - textContainerInset.right)
            let placeholderHeight = placeholderLabel.sizeThatFits(
                CGSize(width: insetWidth, height: .greatestFiniteMagnitude)
            ).height + textContainerInset.top + textContainerInset.bottom
            measured = max(measured, placeholderHeight)
        }
        return measured
    }

    func measuredHeight(forWidth width: CGFloat) -> CGFloat {
        let clampedWidth = max(1, width)
        let measured = computeHeight(forWidth: clampedWidth)
        lastMeasuredWidth = clampedWidth
        lastMeasuredHeight = measured
        return measured
    }

    func invalidateHeightIfNeeded(force: Bool = false) {
        if force {
            invalidateIntrinsicContentSize()
            return
        }
        let width = bounds.width > 1 ? bounds.width : lastMeasuredWidth
        guard width > 1 else {
            invalidateIntrinsicContentSize()
            return
        }
        let nextHeight = computeHeight(forWidth: width)
        if abs(nextHeight - lastMeasuredHeight) > 0.5 {
            lastMeasuredHeight = nextHeight
            invalidateIntrinsicContentSize()
        }
    }

    override var bounds: CGRect {
        didSet {
            if abs(bounds.width - oldValue.width) > 0.5 {
                invalidateHeightIfNeeded(force: true)
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = max(0, bounds.width - textContainerInset.left - textContainerInset.right)
        let size = placeholderLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        placeholderLabel.frame = CGRect(
            x: textContainerInset.left,
            y: textContainerInset.top,
            width: width,
            height: size.height
        )
    }

    func updatePlaceholderVisibility() {
        placeholderLabel.isHidden = !(text ?? "").isEmpty
    }
}
