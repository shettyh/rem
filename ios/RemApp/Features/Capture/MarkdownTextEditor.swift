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
                && ns.substring(with: NSRange(location: clampedLoc - 1, length: 1)) != "\n"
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
                && ns.substring(with: NSRange(location: clampedLoc - 1, length: 1)) != "\n"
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
    /// item marker to exit the list cleanly. Returns `nil` for regular paragraphs.
    static func smartNewlinePatch(in text: String, at selectedRange: NSRange) -> MarkdownEditPatch? {
        guard selectedRange.length == 0 else { return nil }
        let ns = text as NSString
        let safe = safeComposedRange(in: ns, for: selectedRange)
        let loc = safe.location
        let lineRange = ns.lineRange(for: NSRange(location: loc, length: 0))
        let linePrefixLen = loc - lineRange.location
        guard linePrefixLen > 0 else { return nil }

        let beforeCaret = ns.substring(with: NSRange(location: lineRange.location, length: linePrefixLen))
        let leadingSpaces = String(beforeCaret.prefix(while: { $0 == " " || $0 == "\t" }))
        let afterIndent = String(beforeCaret.dropFirst(leadingSpaces.count))

        // 1. Bullet list (`- `, `* `, `+ `)
        if afterIndent.hasPrefix("- ") || afterIndent.hasPrefix("* ") || afterIndent.hasPrefix("+ ") {
            let marker = String(afterIndent.prefix(2))
            let rest = String(afterIndent.dropFirst(2))
            if rest.trimmingCharacters(in: .whitespaces).isEmpty {
                // Empty bullet -> remove marker to exit list
                let clearRange = NSRange(location: lineRange.location, length: linePrefixLen)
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
                let rest = String(afterIndent[afterIndent.index(after: afterDot)...])
                if rest.trimmingCharacters(in: .whitespaces).isEmpty {
                    let clearRange = NSRange(location: lineRange.location, length: linePrefixLen)
                    return MarkdownEditPatch(
                        replaceRange: clearRange,
                        replacement: "",
                        nextSelectedRange: NSRange(location: lineRange.location, length: 0),
                        isPlaceholderSelection: false
                    )
                }
                let insertion = "\n\(leadingSpaces)\(number + 1). "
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
            let rest = afterIndent.hasPrefix("> ") ? String(afterIndent.dropFirst(2)) : ""
            if rest.trimmingCharacters(in: .whitespaces).isEmpty {
                let clearRange = NSRange(location: lineRange.location, length: linePrefixLen)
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

        // Block-level check on current line
        let lineRange = ns.lineRange(for: NSRange(location: safe.location, length: 0))
        let line = ns.substring(with: lineRange)
        let trimmedLine = line.trimmingCharacters(in: .whitespaces)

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

        // Fast fence parity scan (skips entirely if no code fences exist in document)
        if ns.contains("```") || ns.contains("~~~") {
            var fenceCount = 0
            var scan = 0
            while scan < lineRange.location {
                let lr = ns.lineRange(for: NSRange(location: scan, length: 0))
                let firstNonSpace = skipSpaces(in: ns, from: lr.location, limit: NSMaxRange(lr))
                if firstNonSpace + 2 < NSMaxRange(lr) {
                    let c0 = ns.character(at: firstNonSpace)
                    if (c0 == 96 || c0 == 126)
                        && ns.character(at: firstNonSpace + 1) == c0
                        && ns.character(at: firstNonSpace + 2) == c0
                    {
                        fenceCount += 1
                    }
                }
                let next = NSMaxRange(lr)
                if next <= scan { break }
                scan = next
            }
            if fenceCount % 2 == 1 {
                marks.insert(.codeBlock)
            }
        }

        let lineNS = line as NSString
        let relOffset = max(0, min(safe.location - lineRange.location, lineNS.length))
        let relEnd = min(relOffset + safe.length, lineNS.length)
        let beforeInLine = lineNS.substring(to: relOffset)
        let afterInLine = lineNS.substring(from: relEnd)

        let tickCountBefore = beforeInLine.filter { $0 == "`" }.count
        let tickCountAfter = afterInLine.filter { $0 == "`" }.count
        if !marks.contains(.codeBlock) && tickCountBefore % 2 == 1 && tickCountAfter >= 1 {
            marks.insert(.inlineCode)
        }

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

        let dollarBefore = beforeInLine.filter { $0 == "$" }.count
        let dollarAfter = afterInLine.filter { $0 == "$" }.count
        if !marks.contains(.inlineCode) && dollarBefore % 2 == 1 && dollarAfter >= 1 {
            marks.insert(.inlineMath)
        }

        if let lastOpen = beforeInLine.range(of: "{{c", options: [.backwards, .caseInsensitive]) {
            let afterOpen = beforeInLine[lastOpen.upperBound...]
            if !afterOpen.contains("}}") && afterInLine.contains("}}") {
                marks.insert(.cloze)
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

        if hasSelection {
            // Case 1: Selection itself includes surrounding delimiters (e.g. `**word**`)
            if clampedLen >= dLen * 2,
               selected.hasPrefix(delimiter),
               selected.hasSuffix(delimiter)
            {
                let doubleDelim = delimiter + delimiter
                let isActuallyDouble = avoidDoubledDelimiter
                    && selected.hasPrefix(doubleDelim)
                    && selected.hasSuffix(doubleDelim)
                    && !selected.hasPrefix(delimiter + doubleDelim)
                if !isActuallyDouble {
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
                if surroundingMatches && avoidDoubledDelimiter {
                    let prevDouble = clampedLoc >= dLen * 2
                        && ns.substring(with: NSRange(location: clampedLoc - dLen * 2, length: dLen * 2)) == delimiter + delimiter
                    let nextDouble = NSMaxRange(safeRange) + dLen * 2 <= ns.length
                        && ns.substring(with: NSRange(location: NSMaxRange(safeRange), length: dLen * 2)) == delimiter + delimiter
                    if prevDouble && nextDouble {
                        surroundingMatches = false
                    }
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

            // Default: Wrap selection
            let replacement = "\(delimiter)\(selected)\(delimiter)"
            return MarkdownEditPatch(
                replaceRange: safeRange,
                replacement: replacement,
                nextSelectedRange: NSRange(location: clampedLoc + (replacement as NSString).length, length: 0),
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
                && ns.substring(with: NSRange(location: clampedLoc - 1, length: 1)) != "\n"
            let lines = selected.components(separatedBy: "\n")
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
            let replacement = (needsLeadingNewline && !allHavePrefix ? "\n" : "") + transformed.joined(separator: "\n")
            return MarkdownEditPatch(
                replaceRange: safeRange,
                replacement: replacement,
                nextSelectedRange: NSRange(location: clampedLoc + (replacement as NSString).length, length: 0),
                isPlaceholderSelection: false
            )
        } else {
            // Inspect current line: if it already starts with this prefix, toggle it off!
            let lineRange = ns.lineRange(for: NSRange(location: clampedLoc, length: 0))
            let rawLine = ns.substring(with: lineRange)
            let hasNewline = rawLine.hasSuffix("\n")
            let lineBody = hasNewline ? String(rawLine.dropLast()) : rawLine
            if lineHasPrefix(lineBody, kind: kind) {
                let stripped = stripLinePrefix(lineBody, kind: kind)
                let removedLen = (lineBody as NSString).length - (stripped as NSString).length
                let replacement = hasNewline ? "\(stripped)\n" : stripped
                let nextLoc = max(lineRange.location, clampedLoc - removedLen)
                return MarkdownEditPatch(
                    replaceRange: lineRange,
                    replacement: replacement,
                    nextSelectedRange: NSRange(location: nextLoc, length: 0),
                    isPlaceholderSelection: false
                )
            }

            let needsLeadingNewline = clampedLoc > 0
                && ns.substring(with: NSRange(location: clampedLoc - 1, length: 1)) != "\n"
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
        let clampedLevel = max(1, min(3, level))
        let hashes = String(repeating: "#", count: clampedLevel)
        let clampedLoc = safeRange.location

        if !hasSelection && ns.length > 0 {
            let lineRange = ns.lineRange(for: NSRange(location: clampedLoc, length: 0))
            let rawLine = ns.substring(with: lineRange)
            let hasNewline = rawLine.hasSuffix("\n")
            let body = hasNewline ? String(rawLine.dropLast()) : rawLine
            let trimmed = body.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                let existingHashes = trimmed.prefix(while: { $0 == "#" }).count
                if (1...6).contains(existingHashes), trimmed.dropFirst(existingHashes).first == " " {
                    let content = String(trimmed.dropFirst(existingHashes + 1))
                    let newLine = existingHashes == clampedLevel ? content : "\(hashes) \(content)"
                    let replacement = hasNewline ? "\(newLine)\n" : newLine
                    let nextLoc = lineRange.location + (newLine as NSString).length
                    return MarkdownEditPatch(
                        replaceRange: lineRange,
                        replacement: replacement,
                        nextSelectedRange: NSRange(location: nextLoc, length: 0),
                        isPlaceholderSelection: false
                    )
                }
            }
        }

        let needsLeadingNewline = clampedLoc > 0
            && ns.substring(with: NSRange(location: clampedLoc - 1, length: 1)) != "\n"
        let prefix = (needsLeadingNewline ? "\n" : "") + "\(hashes) "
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

    private static func skipSpaces(in ns: NSString, from start: Int, limit: Int) -> Int {
        var idx = start
        while idx < limit && (ns.character(at: idx) == 32 || ns.character(at: idx) == 9) {
            idx += 1
        }
        return idx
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

    func focus() {
        textView?.becomeFirstResponder()
    }

    func blur() {
        textView?.resignFirstResponder()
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
            binding.wrappedValue = updated
            lastSelectedRange = NSRange(location: nextLoc, length: 0)
            programmaticSelectionRange = nil
            isProgrammaticSelection = false
            refreshActiveMarks(text: updated, range: lastSelectedRange)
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
        isApplyingProgrammaticEdit = true
        defer { isApplyingProgrammaticEdit = false }
        um.undo()
        syncAfterUndoRedo(tv: tv, binding: binding)
    }

    func redo(binding: Binding<String>) {
        guard let tv = textView, let um = tv.undoManager, um.canRedo else { return }
        isApplyingProgrammaticEdit = true
        defer { isApplyingProgrammaticEdit = false }
        um.redo()
        syncAfterUndoRedo(tv: tv, binding: binding)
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
        if let ptv = textView as? PlaceholderTextView {
            ptv.syncActiveRevealRange(isFocused: textView.isFirstResponder)
            ptv.resetTypingAttributesIfSafe()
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

    private func performUndoSafeReplace(
        on tv: UITextView,
        replaceRange: NSRange,
        replacement: String,
        nextSelectedRange: NSRange,
        isPlaceholderSelection: Bool,
        binding: Binding<String>
    ) {
        isApplyingProgrammaticEdit = true
        programmaticSelectionRange = isPlaceholderSelection ? nextSelectedRange : nil
        isProgrammaticSelection = isPlaceholderSelection
        defer { isApplyingProgrammaticEdit = false }

        if let start = tv.position(from: tv.beginningOfDocument, offset: replaceRange.location),
           let end = tv.position(from: start, offset: replaceRange.length),
           let uiRange = tv.textRange(from: start, to: end)
        {
            tv.replace(uiRange, withText: replacement)
        } else {
            let current = (tv.text ?? "") as NSString
            tv.text = current.replacingCharacters(in: replaceRange, with: replacement)
        }

        let updatedText = tv.text ?? ""
        let clampedNext = MarkdownFormatter.safeComposedRange(in: updatedText as NSString, for: nextSelectedRange)
        tv.selectedRange = clampedNext
        lastSelectedRange = clampedNext
        if isPlaceholderSelection {
            programmaticSelectionRange = clampedNext
        }

        if let ptv = tv as? PlaceholderTextView {
            ptv.updatePlaceholderVisibility()
            ptv.syncActiveRevealRange()
            ptv.resetTypingAttributesIfSafe()
            ptv.invalidateHeightIfNeeded()
        } else {
            tv.invalidateIntrinsicContentSize()
        }

        // Sync binding synchronously while inside the edit guard so `updateUIView` sees
        // `uiView.text == text` and never assigns `uiView.text = text` (which wipes undoManager).
        if binding.wrappedValue != updatedText {
            binding.wrappedValue = updatedText
        }
        refreshUndoState()
        refreshActiveMarks(text: updatedText, range: clampedNext)
    }

    private func syncAfterUndoRedo(tv: UITextView, binding: Binding<String>) {
        programmaticSelectionRange = nil
        isProgrammaticSelection = false
        let updatedText = tv.text ?? ""
        if let ptv = tv as? PlaceholderTextView {
            ptv.updatePlaceholderVisibility()
            ptv.syncActiveRevealRange()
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
        controller.refreshUndoState()
        return tv
    }

    func updateUIView(_ uiView: PlaceholderTextView, context: Context) {
        context.coordinator.parent = self
        controller.textView = uiView

        if uiView.text != text && !controller.isApplyingProgrammaticEdit {
            let previousSelection = uiView.selectedRange
            uiView.text = text
            let clamped = MarkdownFormatter.safeComposedRange(in: text as NSString, for: previousSelection)
            uiView.selectedRange = clamped
            uiView.syncActiveRevealRange()
            uiView.invalidateHeightIfNeeded(force: true)
            controller.refreshUndoState()
        }

        uiView.configureTypographyIfNeeded(basePointSize: basePointSize, baseFontWeight: baseWeight)
        if uiView.placeholder != placeholder {
            uiView.placeholder = placeholder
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
            if let ptv = textView as? PlaceholderTextView {
                ptv.syncActiveRevealRange(isFocused: true)
            }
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
                ptv.updatePlaceholderVisibility()
                if textView.markedTextRange == nil {
                    ptv.syncActiveRevealRange(isFocused: textView.isFirstResponder)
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
            if let ptv = textView as? PlaceholderTextView, textView.markedTextRange == nil {
                ptv.syncActiveRevealRange(isFocused: textView.isFirstResponder)
            }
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
        let nextTheme = MarkdownEditorTheme(
            basePointSize: basePointSize,
            baseWeight: baseFontWeight,
            traitCollection: traitCollection
        )
        placeholderLabel.font = nextTheme.bodyFont
        placeholderLabel.textColor = UIColor(RemColor.faint).resolvedColor(with: traitCollection)
        font = nextTheme.bodyFont
        textColor = nextTheme.textColor
        markdownStorage?.updateTheme(nextTheme)
        resetTypingAttributesIfSafe()
        invalidateHeightIfNeeded(force: true)
    }

    /// Resets `typingAttributes` to clean base attributes whenever IME composition is not active,
    /// preventing newly typed text from inheriting dimmed Markdown syntax colors or heading sizes.
    func resetTypingAttributesIfSafe() {
        guard markedTextRange == nil, let theme = markdownStorage?.theme else { return }
        typingAttributes = theme.baseAttributes
    }

    @discardableResult
    override func becomeFirstResponder() -> Bool {
        let didBecome = super.becomeFirstResponder()
        if didBecome {
            syncActiveRevealRange(isFocused: true)
        }
        return didBecome
    }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        let didResign = super.resignFirstResponder()
        if didResign {
            syncActiveRevealRange(isFocused: false)
        }
        return didResign
    }

    /// Synchronizes Bear 2–style caret-aware syntax hiding with the current focus and selection.
    /// Reveals syntax only on the paragraph(s) enclosing `selectedRange` while focused (skipping
    /// active IME composition), and collapses all markers to clean WYSIWYG when unfocused.
    func syncActiveRevealRange(isFocused: Bool? = nil) {
        guard !isSyncingActiveRevealRange, let storage = markdownStorage else { return }
        isSyncingActiveRevealRange = true
        defer { isSyncingActiveRevealRange = false }

        let focused = isFocused ?? isFirstResponder
        guard focused else {
            if storage.updateActiveRevealRange(nil) {
                invalidateHeightIfNeeded()
            }
            return
        }

        guard markedTextRange == nil else { return }
        let ns = (text ?? "") as NSString
        let targetRange: NSRange
        if ns.length == 0 {
            targetRange = NSRange(location: 0, length: 0)
        } else {
            let safe = MarkdownFormatter.safeComposedRange(in: ns, for: selectedRange)
            targetRange = ns.paragraphRange(for: safe)
        }

        if storage.updateActiveRevealRange(targetRange) {
            invalidateHeightIfNeeded()
        }
    }

    func measuredHeight(forWidth width: CGFloat) -> CGFloat {
        let clampedWidth = max(1, width)
        let target = CGSize(width: clampedWidth, height: .greatestFiniteMagnitude)
        let measured = sizeThatFits(target).height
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
        let nextHeight = sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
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
