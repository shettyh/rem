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
    case link
    case cloze(index: UInt32)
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
}

/// Pure selection-aware Markdown formatter used by `QuickCaptureSheet`'s unified toolbar.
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

        let replacement: String
        let nextRange: NSRange
        var isPlaceholder = false

        switch action {
        case .bold:
            let inner = hasSelection ? selected : "text"
            replacement = "**\(inner)**"
            isPlaceholder = !hasSelection
            nextRange = hasSelection
                ? NSRange(location: clampedLoc + (replacement as NSString).length, length: 0)
                : NSRange(location: clampedLoc + 2, length: (inner as NSString).length)

        case .italic:
            let inner = hasSelection ? selected : "text"
            replacement = "*\(inner)*"
            isPlaceholder = !hasSelection
            nextRange = hasSelection
                ? NSRange(location: clampedLoc + (replacement as NSString).length, length: 0)
                : NSRange(location: clampedLoc + 1, length: (inner as NSString).length)

        case .strikethrough:
            let inner = hasSelection ? selected : "text"
            replacement = "~~\(inner)~~"
            isPlaceholder = !hasSelection
            nextRange = hasSelection
                ? NSRange(location: clampedLoc + (replacement as NSString).length, length: 0)
                : NSRange(location: clampedLoc + 2, length: (inner as NSString).length)

        case .inlineCode:
            let inner = hasSelection ? selected : "code"
            replacement = "`\(inner)`"
            isPlaceholder = !hasSelection
            nextRange = hasSelection
                ? NSRange(location: clampedLoc + (replacement as NSString).length, length: 0)
                : NSRange(location: clampedLoc + 1, length: (inner as NSString).length)

        case .codeBlock:
            let needsLeadingNewline = clampedLoc > 0
                && ns.substring(with: NSRange(location: clampedLoc - 1, length: 1)) != "\n"
            let prefix = needsLeadingNewline ? "\n```\n" : "```\n"
            replacement = "\(prefix)\(selected)\n```\n"
            let cursorLoc = clampedLoc + (prefix as NSString).length + (selected as NSString).length
            nextRange = NSRange(location: cursorLoc, length: 0)

        case .bulletList:
            let needsLeadingNewline = clampedLoc > 0
                && ns.substring(with: NSRange(location: clampedLoc - 1, length: 1)) != "\n"
            if hasSelection {
                let lines = selected.components(separatedBy: "\n")
                let bulleted = lines.map { line -> String in
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("- ") { return line }
                    return "- \(line)"
                }.joined(separator: "\n")
                replacement = (needsLeadingNewline ? "\n" : "") + bulleted
            } else {
                replacement = (needsLeadingNewline ? "\n" : "") + "- "
            }
            nextRange = NSRange(location: clampedLoc + (replacement as NSString).length, length: 0)

        case .orderedList:
            let needsLeadingNewline = clampedLoc > 0
                && ns.substring(with: NSRange(location: clampedLoc - 1, length: 1)) != "\n"
            if hasSelection {
                let lines = selected.components(separatedBy: "\n")
                let numbered = lines.enumerated().map { idx, line -> String in
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.range(of: #"^\d+\.\s"#, options: .regularExpression) != nil { return line }
                    return "\(idx + 1). \(line)"
                }.joined(separator: "\n")
                replacement = (needsLeadingNewline ? "\n" : "") + numbered
            } else {
                replacement = (needsLeadingNewline ? "\n" : "") + "1. "
            }
            nextRange = NSRange(location: clampedLoc + (replacement as NSString).length, length: 0)

        case .blockquote:
            let needsLeadingNewline = clampedLoc > 0
                && ns.substring(with: NSRange(location: clampedLoc - 1, length: 1)) != "\n"
            if hasSelection {
                let lines = selected.components(separatedBy: "\n")
                let quoted = lines.map { line -> String in
                    line.trimmingCharacters(in: .whitespaces).hasPrefix("> ") ? line : "> \(line)"
                }.joined(separator: "\n")
                replacement = (needsLeadingNewline ? "\n" : "") + quoted
            } else {
                replacement = (needsLeadingNewline ? "\n" : "") + "> "
            }
            nextRange = NSRange(location: clampedLoc + (replacement as NSString).length, length: 0)

        case .heading(let level):
            let clampedLevel = max(1, min(3, level))
            let hashes = String(repeating: "#", count: clampedLevel)
            let needsLeadingNewline = clampedLoc > 0
                && ns.substring(with: NSRange(location: clampedLoc - 1, length: 1)) != "\n"
            let prefix = (needsLeadingNewline ? "\n" : "") + "\(hashes) "
            if hasSelection {
                replacement = "\(prefix)\(selected)"
                nextRange = NSRange(location: clampedLoc + (replacement as NSString).length, length: 0)
            } else {
                let inner = "Heading"
                replacement = "\(prefix)\(inner)"
                isPlaceholder = true
                nextRange = NSRange(location: clampedLoc + (prefix as NSString).length, length: (inner as NSString).length)
            }

        case .inlineMath:
            let inner = hasSelection ? selected : "x^2"
            replacement = "$\(inner)$"
            isPlaceholder = !hasSelection
            nextRange = hasSelection
                ? NSRange(location: clampedLoc + (replacement as NSString).length, length: 0)
                : NSRange(location: clampedLoc + 1, length: (inner as NSString).length)

        case .link:
            if hasSelection {
                let prefix = "[\(selected)]("
                let urlPlaceholder = "https://"
                replacement = "\(prefix)\(urlPlaceholder))"
                isPlaceholder = true
                nextRange = NSRange(
                    location: clampedLoc + (prefix as NSString).length,
                    length: (urlPlaceholder as NSString).length
                )
            } else {
                let labelPlaceholder = "link"
                replacement = "[\(labelPlaceholder)](https://)"
                isPlaceholder = true
                nextRange = NSRange(location: clampedLoc + 1, length: (labelPlaceholder as NSString).length)
            }

        case .cloze(let index):
            let prefix = "{{c\(index)::"
            let inner = hasSelection ? selected : "answer"
            replacement = "\(prefix)\(inner)}}"
            isPlaceholder = !hasSelection
            nextRange = hasSelection
                ? NSRange(location: clampedLoc + (replacement as NSString).length, length: 0)
                : NSRange(location: clampedLoc + (prefix as NSString).length, length: (inner as NSString).length)
        }

        return MarkdownEditPatch(
            replaceRange: safeRange,
            replacement: replacement,
            nextSelectedRange: nextRange,
            isPlaceholderSelection: isPlaceholder
        )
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

    /// Lightweight inspection of active Markdown formatting around the caret/selection for toolbar highlight states.
    static func activeMarks(in text: String, at selectedRange: NSRange) -> MarkdownActiveMarks {
        let ns = text as NSString
        guard ns.length > 0 else { return [] }
        let safe = safeComposedRange(in: ns, for: selectedRange)
        var marks: MarkdownActiveMarks = []

        let lineRange = ns.lineRange(for: NSRange(location: safe.location, length: 0))
        let line = ns.substring(with: lineRange)
        let trimmedLine = line.trimmingCharacters(in: .whitespaces)
        if trimmedLine.hasPrefix("- ") || trimmedLine.hasPrefix("* ") {
            marks.insert(.bulletList)
        }

        let prefixBeforeCaret = ns.substring(to: safe.location)
        let fenceLines = prefixBeforeCaret.components(separatedBy: "\n").filter {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("```")
        }
        if fenceLines.count % 2 == 1 {
            marks.insert(.codeBlock)
        }

        let relOffset = max(0, min(safe.location - lineRange.location, (line as NSString).length))
        let lineNS = line as NSString
        let beforeInLine = lineNS.substring(to: relOffset)
        let afterInLine = lineNS.substring(from: min(relOffset + safe.length, lineNS.length))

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

        return marks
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

    /// Removes `![](asset:<hash>)`, `![...](asset:<hash>)`, and `[...](asset:<hash>)` lines cleanly.
    static func removeAssetReference(hash: String, from text: String) -> String {
        let pattern = "\\n?!?\\[[^\\]]*\\]\\(asset:\(NSRegularExpression.escapedPattern(for: hash))\\)\\n?"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        let stripped = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "\n")
        return stripped.trimmingCharacters(in: .newlines)
    }
}

/// Bridge allowing `QuickCaptureSheet` to focus/resign, undo/redo, insert at saved caret,
/// or format the active `UITextView` directly while preserving native `undoManager`.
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

    /// Inserts arbitrary text (e.g., photo markdown) at the saved caret even after a modal picker resigned focus.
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
        canUndo = textView?.undoManager?.canUndo ?? false
        canRedo = textView?.undoManager?.canRedo ?? false
    }

    func refreshActiveMarks(text: String, range: NSRange) {
        activeMarks = MarkdownFormatter.activeMarks(in: text, at: range)
    }

    internal func handleSelectionChanged(in textView: UITextView) {
        let range = textView.selectedRange
        lastSelectedRange = range
        if let expected = programmaticSelectionRange {
            if range == expected {
                isProgrammaticSelection = true
            } else {
                programmaticSelectionRange = nil
                isProgrammaticSelection = false
            }
        } else {
            isProgrammaticSelection = false
        }
        refreshActiveMarks(text: textView.text ?? "", range: range)
    }

    internal func handleTextChanged(in textView: UITextView) {
        if !isApplyingProgrammaticEdit {
            programmaticSelectionRange = nil
            isProgrammaticSelection = false
        }
        lastSelectedRange = textView.selectedRange
        refreshUndoState()
        refreshActiveMarks(text: textView.text ?? "", range: textView.selectedRange)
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
        }
        // Sync binding synchronously while inside the edit guard so `updateUIView` sees
        // `uiView.text == text` and never assigns `uiView.text = text` (which wipes undoManager).
        if binding.wrappedValue != updatedText {
            binding.wrappedValue = updatedText
        }
        tv.invalidateIntrinsicContentSize()
        refreshUndoState()
        refreshActiveMarks(text: updatedText, range: clampedNext)
    }

    private func syncAfterUndoRedo(tv: UITextView, binding: Binding<String>) {
        programmaticSelectionRange = nil
        isProgrammaticSelection = false
        let updatedText = tv.text ?? ""
        if let ptv = tv as? PlaceholderTextView {
            ptv.updatePlaceholderVisibility()
        }
        if binding.wrappedValue != updatedText {
            binding.wrappedValue = updatedText
        }
        lastSelectedRange = tv.selectedRange
        tv.invalidateIntrinsicContentSize()
        refreshUndoState()
        refreshActiveMarks(text: updatedText, range: tv.selectedRange)
    }
}

/// Auto-sizing native `UITextView` with placeholder, live selection tracking, and zero scrolling conflict inside SwiftUI `ScrollView`.
struct AutoSizingMarkdownTextView: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let font: UIFont
    let minHeight: CGFloat
    let controller: MarkdownFieldController
    let onFocusChange: (Bool) -> Void
    let onSelectionChange: (NSRange) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    private var scaledFont: UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(for: font)
    }

    func makeUIView(context: Context) -> PlaceholderTextView {
        let tv = PlaceholderTextView()
        tv.delegate = context.coordinator
        tv.backgroundColor = .clear
        tv.isScrollEnabled = false
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.font = scaledFont
        tv.adjustsFontForContentSizeCategory = true
        tv.textColor = UIColor(RemColor.text)
        tv.tintColor = UIColor(RemColor.accent)
        // Clear UIKit's iPad shortcut bar groups so `RemUnifiedCapsuleToolbar` is the single control plane
        // without interfering with QuickType predictive suggestions.
        tv.inputAssistantItem.leadingBarButtonGroups = []
        tv.inputAssistantItem.trailingBarButtonGroups = []
        tv.placeholder = placeholder
        tv.placeholderColor = UIColor(RemColor.faint)
        tv.minHeight = minHeight
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.setContentHuggingPriority(.defaultHigh, for: .vertical)
        tv.text = text
        tv.updatePlaceholderVisibility()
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
            uiView.invalidateIntrinsicContentSize()
            controller.refreshUndoState()
        }
        uiView.font = scaledFont
        uiView.adjustsFontForContentSizeCategory = true
        uiView.textColor = UIColor(RemColor.text)
        uiView.tintColor = UIColor(RemColor.accent)
        uiView.placeholder = placeholder
        uiView.placeholderColor = UIColor(RemColor.faint)
        uiView.minHeight = minHeight
        uiView.updatePlaceholderVisibility()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PlaceholderTextView, context: Context) -> CGSize? {
        let fallbackWidth = uiView.bounds.width > 1
            ? uiView.bounds.width
            : (uiView.superview?.bounds.width ?? 320)
        let width = max(1, proposal.width ?? fallbackWidth)
        let target = CGSize(width: width, height: .greatestFiniteMagnitude)
        let measured = uiView.sizeThatFits(target)
        return CGSize(width: width, height: max(minHeight, ceil(measured.height)))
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
            // still insert at the last active caret position.
            parent.controller.refreshUndoState()
            parent.onFocusChange(false)
            parent.onSelectionChange(NSRange(location: 0, length: 0))
        }

        func textViewDidChange(_ textView: UITextView) {
            if let ptv = textView as? PlaceholderTextView {
                ptv.updatePlaceholderVisibility()
            }
            let updated = textView.text ?? ""
            if parent.text != updated {
                parent.text = updated
            }
            textView.invalidateIntrinsicContentSize()
            parent.controller.handleTextChanged(in: textView)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !parent.controller.isApplyingProgrammaticEdit else { return }
            parent.controller.handleSelectionChanged(in: textView)
            parent.onSelectionChange(textView.selectedRange)
        }
    }
}

final class PlaceholderTextView: UITextView {
    private let placeholderLabel = UILabel()
    var minHeight: CGFloat = 44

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

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        placeholderLabel.numberOfLines = 0
        placeholderLabel.isUserInteractionEnabled = false
        addSubview(placeholderLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var bounds: CGRect {
        didSet {
            if abs(bounds.width - oldValue.width) > 0.5 {
                invalidateIntrinsicContentSize()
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
