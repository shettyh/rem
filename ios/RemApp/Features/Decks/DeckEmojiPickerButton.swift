import SwiftUI
import UIKit

/// Validation, single-grapheme extraction, and patch helpers matching `rem-sync-reduce`'s `validate_deck_icon`.
enum DeckIconInput {
    static let maxUtf8Bytes = 64

    /// Returns whether `raw` (after trimming whitespace/newlines) is a valid single-grapheme emoji deck icon:
    /// non-empty, <= 64 UTF-8 bytes, exactly 1 extended grapheme cluster, no control/PUA/disallowed-format/BiDi/
    /// invisible scalars, and represents an actual emoji grapheme.
    static func isValidIcon(_ raw: String) -> Bool {
        // Reject C1 NEL (U+0085) before trimming (matches Rust `validate_deck_icon` & TS `validateDeckIcon`).
        guard !raw.unicodeScalars.contains(where: { $0.value == 0x0085 }) else {
            return false
        }
        // Trim strict Unicode White_Space (includes \t, \n, \u{000B}, \u{000C}, \r, space, etc.,
        // while never stripping invisible Cf chars like ZWSP U+200B or BOM U+FEFF).
        let trimmed = trimUnicodeWhitespace(raw)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= maxUtf8Bytes,
              trimmed.count == 1
        else {
            return false
        }

        let scalars = Array(trimmed.unicodeScalars)
        guard !scalars.isEmpty else { return false }

        // Reject leading, trailing, or consecutive ZWJ.
        if scalars.first?.value == 0x200D || scalars.last?.value == 0x200D {
            return false
        }
        var prevWasZwj = false
        for scalar in scalars {
            if isDisallowedScalar(scalar) {
                return false
            }
            let isZwj = scalar.value == 0x200D
            if isZwj && prevWasZwj {
                return false
            }
            prevWasZwj = isZwj
        }

        // Subdivision flag tag scalars (U+E0020..=U+E007F) are only valid in `🏴` tag sequences
        // with >= 1 tag body scalar in U+E0020..=U+E007E terminated by CANCEL TAG (U+E007F).
        let containsTagScalar = scalars.contains(where: isTagScalar)
        if containsTagScalar {
            guard scalars.count >= 3,
                  scalars.first?.value == 0x1F3F4,
                  scalars.last?.value == 0xE007F,
                  scalars.dropFirst().dropLast().allSatisfy({ (0xE0020...0xE007E).contains($0.value) })
            else {
                return false
            }
        }

        // (a) 2-scalar regional-indicator flag pair (U+1F1E6..=U+1F1FF).
        if scalars.count == 2 && scalars.allSatisfy(isRegionalIndicator) {
            return true
        }

        // (b) Keycap sequence: [#*0-9] + optional U+FE0F + U+20E3.
        if isKeycapSequence(scalars) {
            return true
        }

        // Combining enclosing keycap (U+20E3) is only valid in a keycap sequence.
        if scalars.contains(where: { $0.value == 0x20E3 }) {
            return false
        }

        // (c) Pictograph / ZWJ / skin-tone / VS16 / subdivision tag sequence.
        // Reject lone skin tone modifiers (U+1F3FB..=U+1F3FF) and non-emoji scalars;
        // accept Emoji_Presentation pictographs or non-keycap Emoji scalars paired with VS16 or a skin tone modifier.
        var hasEmojiPresentationPictograph = false
        var hasBaseEmoji = false
        var hasVS16 = false
        var hasSkinTone = false

        for scalar in scalars {
            if isSkinToneModifier(scalar) {
                hasSkinTone = true
            } else if scalar.value == 0xFE0F {
                hasVS16 = true
            } else if scalar.value == 0x200D || isTagScalar(scalar) {
                continue
            } else if isRegionalIndicator(scalar) || isKeycapBase(scalar) {
                return false
            } else if scalar.properties.isEmojiPresentation {
                hasEmojiPresentationPictograph = true
                hasBaseEmoji = true
            } else if scalar.properties.isEmoji {
                hasBaseEmoji = true
            } else {
                return false
            }
        }

        return hasBaseEmoji && (hasEmojiPresentationPictograph || hasVS16 || hasSkinTone)
    }

    /// Normalizes a stored or draft optional icon string (treating blank/whitespace as `nil`).
    static func normalized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = trimUnicodeWhitespace(raw)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Extracts the latest valid single emoji extended grapheme cluster from user input (e.g. an emoji keyboard tap,
    /// pasted text, or hardware keyboard input), ignoring plain text, whitespace, control characters, and oversized graphemes.
    static func extractSingleIcon(from raw: String) -> String? {
        for character in raw.reversed() {
            let candidate = trimUnicodeWhitespace(String(character))
            if isValidIcon(candidate) {
                return candidate
            }
        }
        return nil
    }

    /// Computes the `DeckIconPatchDto?` delta between an initial persisted icon and the current draft icon.
    static func iconPatch(initial: String?, current: String?) -> DeckIconPatchDto? {
        let oldVal = normalized(initial)
        let newVal = normalized(current)
        if oldVal == newVal {
            return nil
        }
        if let newVal {
            return .set(icon: newVal)
        }
        return .clear
    }

    private static func trimUnicodeWhitespace(_ raw: String) -> String {
        var scalars = raw.unicodeScalars[...]
        while let first = scalars.first, first.properties.isWhitespace {
            scalars.removeFirst()
        }
        while let last = scalars.last, last.properties.isWhitespace {
            scalars.removeLast()
        }
        return String(scalars)
    }

    private static func isRegionalIndicator(_ scalar: Unicode.Scalar) -> Bool {
        (0x1F1E6...0x1F1FF).contains(scalar.value)
    }

    private static func isSkinToneModifier(_ scalar: Unicode.Scalar) -> Bool {
        (0x1F3FB...0x1F3FF).contains(scalar.value)
    }

    private static func isTagScalar(_ scalar: Unicode.Scalar) -> Bool {
        (0xE0020...0xE007F).contains(scalar.value)
    }

    private static func isKeycapBase(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 0x0023 || scalar.value == 0x002A || (0x0030...0x0039).contains(scalar.value)
    }

    private static func isKeycapSequence(_ scalars: [Unicode.Scalar]) -> Bool {
        switch scalars.count {
        case 2:
            return isKeycapBase(scalars[0]) && scalars[1].value == 0x20E3
        case 3:
            return isKeycapBase(scalars[0]) && scalars[1].value == 0xFE0F && scalars[2].value == 0x20E3
        default:
            return false
        }
    }

    private static func isDisallowedScalar(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        let category = scalar.properties.generalCategory

        // Reject controls (C0/C1, including NEL U+0085), Private Use Area, surrogates, and unassigned scalars.
        switch category {
        case .control, .privateUse, .surrogate, .unassigned:
            return true
        case .format:
            // Only ZWJ (U+200D) and subdivision flag tag scalars (U+E0020..=U+E007F) are permitted format scalars.
            // Rejects BiDi controls (U+061C, U+200E, U+200F, U+202A..=U+202E, U+2066..=U+2069),
            // ZWSP/ZWNJ/BOM/soft-hyphen/word-joiner (U+200B, U+200C, U+FEFF, U+00AD, U+2060..=U+206F), etc.
            return value != 0x200D && !isTagScalar(scalar)
        case .nonspacingMark:
            // Only VS16 (U+FE0F) is permitted; rejects CGJ (U+034F), VS15 (U+FE0E), and combining marks / Zalgo.
            return value != 0xFE0F
        case .enclosingMark:
            // Only combining enclosing keycap (U+20E3) is permitted.
            return value != 0x20E3
        case .spacingMark:
            return true
        default:
            break
        }

        // Reject invisible Hangul filler characters outside Cf.
        if value == 0x3164 || value == 0x115F || value == 0x1160 || value == 0xFFA0 {
            return true
        }

        return false
    }
}

/// Curated quick-pick emojis for the fallback popover (used when the iOS Emoji keyboard is disabled,
/// when a hardware keyboard is attached, or when browsing from the keyboard accessory bar).
struct DeckEmojiQuickPickItem: Identifiable, Equatable {
    let emoji: String
    let name: String
    var id: String { emoji }

    static let curated: [DeckEmojiQuickPickItem] = [
        .init(emoji: "📚", name: "Books"),
        .init(emoji: "📖", name: "Open Book"),
        .init(emoji: "📝", name: "Memo"),
        .init(emoji: "✏️", name: "Pencil"),
        .init(emoji: "🧠", name: "Brain"),
        .init(emoji: "💡", name: "Light Bulb"),
        .init(emoji: "🔬", name: "Microscope"),
        .init(emoji: "🧬", name: "DNA"),
        .init(emoji: "🧪", name: "Test Tube"),
        .init(emoji: "📐", name: "Triangular Ruler"),
        .init(emoji: "💻", name: "Laptop"),
        .init(emoji: "⚙️", name: "Gear"),
        .init(emoji: "🩺", name: "Stethoscope"),
        .init(emoji: "⚖️", name: "Balance Scale"),
        .init(emoji: "🏛️", name: "Classical Building"),
        .init(emoji: "🎨", name: "Artist Palette"),
        .init(emoji: "🎵", name: "Musical Note"),
        .init(emoji: "📊", name: "Bar Chart"),
        .init(emoji: "🔑", name: "Key"),
        .init(emoji: "🦀", name: "Crab"),
        .init(emoji: "🐍", name: "Snake"),
        .init(emoji: "🦉", name: "Owl"),
        .init(emoji: "🌱", name: "Seedling"),
        .init(emoji: "🌸", name: "Cherry Blossom"),
        .init(emoji: "🌍", name: "Globe"),
        .init(emoji: "☀️", name: "Sun"),
        .init(emoji: "⭐", name: "Star"),
        .init(emoji: "🔥", name: "Fire"),
        .init(emoji: "🇯🇵", name: "Japan Flag"),
        .init(emoji: "🇪🇸", name: "Spain Flag"),
        .init(emoji: "🇫🇷", name: "France Flag"),
        .init(emoji: "🇩🇪", name: "Germany Flag"),
        .init(emoji: "🚀", name: "Rocket"),
        .init(emoji: "⚡", name: "High Voltage"),
        .init(emoji: "🎯", name: "Bullseye"),
        .init(emoji: "🎓", name: "Graduation Cap"),
    ]
}

/// `UITextField` subclass preferring the native iOS system `emoji` keyboard while suppressing
/// phantom edit-menu actions and guarding backspace during IME composition.
final class EmojiKeyboardTextField: UITextField {
    var onDeleteBackward: (@MainActor (UITextField) -> Void)?
    var onMovedToWindow: (@MainActor () -> Void)?

    /// Whether the user currently has the system iOS Emoji keyboard enabled in Settings.
    static var hasSystemEmojiKeyboard: Bool {
        UITextInputMode.activeInputModes.contains { $0.primaryLanguage == "emoji" }
    }

    // UIKit requires a non-nil `textInputContextIdentifier` to query `textInputMode`
    // when activating the keyboard.
    override var textInputContextIdentifier: String? { "" }

    override var textInputMode: UITextInputMode? {
        if let emojiMode = UITextInputMode.activeInputModes.first(where: { $0.primaryLanguage == "emoji" }) {
            return emojiMode
        }
        return super.textInputMode
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        false
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            onMovedToWindow?()
        }
    }

    override func deleteBackward() {
        // Check IME composition and buffer state before UIKit mutates text.
        onDeleteBackward?(self)
        super.deleteBackward()
    }
}

/// Lightweight hidden `UITextField` wrapper that opens the native iOS system `emoji` keyboard
/// (`UITextInputMode.primaryLanguage == "emoji"`) with an accessory toolbar (`Browse`, optional `Remove`, `Done`).
struct EmojiKeyboardField: UIViewRepresentable {
    @Binding var icon: String?
    @Binding var isFocused: Bool
    var onReturn: (() -> Void)? = nil
    var onFocusFailed: (() -> Void)? = nil
    var onRequestFallbackPicker: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UITextField {
        let field = EmojiKeyboardTextField(frame: .zero)
        field.borderStyle = .none
        field.backgroundColor = .clear
        field.textColor = .clear
        field.tintColor = .clear
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.returnKeyType = .next
        field.isAccessibilityElement = false
        field.delegate = context.coordinator
        field.addTarget(
            context.coordinator,
            action: #selector(Coordinator.textDidChange(_:)),
            for: .editingChanged
        )

        let coordinator = context.coordinator
        coordinator.textField = field
        field.inputAccessoryView = coordinator.makeAccessoryToolbar(hasIcon: DeckIconInput.normalized(icon) != nil)
        field.onDeleteBackward = { [weak coordinator] textField in
            coordinator?.handleDeleteBackward(for: textField)
        }
        field.onMovedToWindow = { [weak field, weak coordinator] in
            guard let field, let coordinator else { return }
            coordinator.focusIfNeeded(field)
        }
        return field
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.parent = self
        context.coordinator.textField = uiView
        context.coordinator.updateAccessoryToolbarIfNeeded(hasIcon: DeckIconInput.normalized(icon) != nil)
        if isFocused && !uiView.isFirstResponder {
            context.coordinator.focusIfNeeded(uiView)
        } else if !isFocused && uiView.isFirstResponder {
            uiView.resignFirstResponder()
        }
    }

    static func dismantleUIView(_ uiView: UITextField, coordinator: Coordinator) {
        if let emojiField = uiView as? EmojiKeyboardTextField {
            emojiField.onDeleteBackward = nil
            emojiField.onMovedToWindow = nil
        }
        uiView.removeTarget(coordinator, action: #selector(Coordinator.textDidChange(_:)), for: .editingChanged)
        uiView.delegate = nil
        uiView.inputAccessoryView = nil
        coordinator.textField = nil
        if uiView.isFirstResponder {
            uiView.resignFirstResponder()
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: EmojiKeyboardField
        weak var textField: UITextField?
        private var didRequestFocusInCurrentCycle = false
        private weak var accessoryToolbar: UIToolbar?
        private var lastToolbarHasIcon: Bool?

        init(parent: EmojiKeyboardField) {
            self.parent = parent
        }

        @MainActor
        func makeAccessoryToolbar(hasIcon: Bool) -> UIToolbar {
            let toolbar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
            toolbar.autoresizingMask = [.flexibleWidth]
            accessoryToolbar = toolbar
            configureToolbarItems(toolbar, hasIcon: hasIcon)
            toolbar.sizeToFit()
            return toolbar
        }

        @MainActor
        func updateAccessoryToolbarIfNeeded(hasIcon: Bool) {
            guard let toolbar = accessoryToolbar, lastToolbarHasIcon != hasIcon else { return }
            configureToolbarItems(toolbar, hasIcon: hasIcon)
        }

        @MainActor
        private func configureToolbarItems(_ toolbar: UIToolbar, hasIcon: Bool) {
            lastToolbarHasIcon = hasIcon
            var items: [UIBarButtonItem] = []

            let browseItem = UIBarButtonItem(
                title: "Browse",
                style: .plain,
                target: self,
                action: #selector(handleBrowseTapped)
            )
            browseItem.accessibilityIdentifier = "deckEmoji.toolbarBrowseButton"
            browseItem.accessibilityLabel = "Browse curated emojis"
            items.append(browseItem)

            if hasIcon {
                let removeItem = UIBarButtonItem(
                    title: "Remove",
                    style: .plain,
                    target: self,
                    action: #selector(handleRemoveTapped)
                )
                removeItem.tintColor = .systemRed
                removeItem.accessibilityIdentifier = "deckEmoji.toolbarRemoveButton"
                removeItem.accessibilityLabel = "Remove deck icon"
                items.append(removeItem)
            }

            items.append(UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil))

            let doneItem = UIBarButtonItem(
                barButtonSystemItem: .done,
                target: self,
                action: #selector(handleDoneTapped)
            )
            doneItem.accessibilityIdentifier = "deckEmoji.toolbarDoneButton"
            items.append(doneItem)

            toolbar.setItems(items, animated: false)
        }

        @MainActor
        @objc func handleDoneTapped() {
            textField?.resignFirstResponder()
            parent.isFocused = false
        }

        @MainActor
        @objc func handleRemoveTapped() {
            parent.icon = nil
            updateAccessoryToolbarIfNeeded(hasIcon: false)
            UIAccessibility.post(notification: .announcement, argument: "Deck icon removed")
        }

        @MainActor
        @objc func handleBrowseTapped() {
            textField?.resignFirstResponder()
            parent.isFocused = false
            parent.onRequestFallbackPicker?()
        }

        @MainActor
        func focusIfNeeded(_ textField: UITextField) {
            guard parent.isFocused,
                  !textField.isFirstResponder,
                  textField.window != nil,
                  !didRequestFocusInCurrentCycle
            else {
                return
            }
            didRequestFocusInCurrentCycle = true
            Task { @MainActor [weak self, weak textField] in
                guard let self else { return }
                defer { self.didRequestFocusInCurrentCycle = false }
                guard let textField,
                      self.parent.isFocused,
                      textField.window != nil,
                      !textField.isFirstResponder
                else {
                    return
                }
                let becameFirstResponder = textField.becomeFirstResponder()
                if !becameFirstResponder {
                    self.parent.isFocused = false
                    self.parent.onFocusFailed?()
                }
            }
        }

        @MainActor
        @objc func textDidChange(_ textField: UITextField) {
            // Wait for IME composition (e.g. CJK) to commit before extracting a single emoji grapheme.
            guard textField.markedTextRange == nil else { return }
            let raw = textField.text ?? ""
            guard !raw.isEmpty else { return }
            if let extracted = DeckIconInput.extractSingleIcon(from: raw) {
                parent.icon = extracted
                updateAccessoryToolbarIfNeeded(hasIcon: true)
                UIAccessibility.post(
                    notification: .announcement,
                    argument: "Selected deck icon \(extracted)"
                )
            }
            textField.text = ""
        }

        @MainActor
        func handleDeleteBackward(for textField: UITextField) {
            // Guard against clearing an existing icon while deleting IME marked text or buffered characters.
            guard textField.markedTextRange == nil, (textField.text ?? "").isEmpty else {
                return
            }
            if DeckIconInput.normalized(parent.icon) != nil {
                parent.icon = nil
                updateAccessoryToolbarIfNeeded(hasIcon: false)
                UIAccessibility.post(notification: .announcement, argument: "Deck icon removed")
            }
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.parent.isFocused {
                    self.parent.isFocused = false
                }
            }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.parent.isFocused = false
                self.parent.onReturn?()
            }
            return false
        }
    }
}

/// Compact curated emoji popover/sheet fallback for devices without an enabled system Emoji keyboard,
/// hardware keyboards, or quick browsing from the keyboard accessory toolbar.
private struct DeckEmojiFallbackPickerView: View {
    @Binding var icon: String?
    var onSelect: (String) -> Void
    var onRemove: () -> Void
    var onSwitchToKeyboard: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    private let columns = Array(repeating: GridItem(.flexible(minimum: 44), spacing: 6), count: 6)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(DeckEmojiQuickPickItem.curated) { item in
                            let isSelected = DeckIconInput.normalized(icon) == item.emoji
                            Button {
                                onSelect(item.emoji)
                                dismiss()
                            } label: {
                                Text(item.emoji)
                                    .font(.system(size: 24))
                                    .frame(minWidth: 44, minHeight: 44)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(isSelected ? RemColor.accentTint : Color.clear)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(
                                                isSelected ? RemColor.accent : Color.clear,
                                                lineWidth: 1.5
                                            )
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(item.name)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .accessibilityIdentifier("deckEmoji.quickPick.\(item.emoji)")
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Tip: Press 🌐 or ⌃⌘Space on a hardware keyboard to pick any system emoji.")
                            .font(.caption)
                            .foregroundStyle(RemColor.muted)

                        if let onSwitchToKeyboard {
                            Button {
                                dismiss()
                                onSwitchToKeyboard()
                            } label: {
                                Label("Use System Emoji Keyboard", systemImage: "keyboard")
                                    .font(.footnote.weight(.medium))
                            }
                            .tint(RemColor.accent)
                            .accessibilityIdentifier("deckEmoji.useKeyboardButton")
                        }
                    }
                    .padding(.top, 2)
                }
                .padding(16)
            }
            .navigationTitle("Choose Icon")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if DeckIconInput.normalized(icon) != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Remove", role: .destructive) {
                            onRemove()
                            dismiss()
                        }
                        .accessibilityIdentifier("deckEmoji.fallbackRemoveButton")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("deckEmoji.fallbackDoneButton")
                }
            }
        }
        .frame(minWidth: 300, minHeight: 340)
        .presentationCompactAdaptation(.sheet)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

/// Tappable deck icon badge that opens the native iOS emoji keyboard when activated,
/// with an automatic fallback popover when the Emoji keyboard is unavailable.
struct DeckEmojiPickerButton: View {
    @Binding var icon: String?
    @Binding var isEditingEmoji: Bool
    var hasSubdecks: Bool = false
    var buttonIdentifier: String = "deck.iconButton"
    var onReturn: (() -> Void)? = nil

    @State private var showFallbackPicker: Bool = false

    private var normalizedIcon: String? {
        DeckIconInput.normalized(icon)
    }

    private var isActive: Bool {
        isEditingEmoji || showFallbackPicker
    }

    var body: some View {
        Button {
            if isEditingEmoji {
                isEditingEmoji = false
            } else if showFallbackPicker {
                showFallbackPicker = false
            } else if EmojiKeyboardTextField.hasSystemEmojiKeyboard {
                isEditingEmoji = true
            } else {
                showFallbackPicker = true
            }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isActive ? RemColor.accentTint : RemColor.bgInset)
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        isActive ? RemColor.accent : RemColor.border,
                        lineWidth: isActive ? 1.5 : 0.75
                    )

                if let emoji = normalizedIcon {
                    Text(emoji)
                        .font(.system(size: 20))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                } else {
                    Image(systemName: hasSubdecks ? "folder" : "rectangle.stack")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(isActive ? RemColor.accent : RemColor.muted)
                }
            }
            .frame(width: 36, height: 36)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(normalizedIcon.map { "Deck icon \($0)" } ?? "Choose deck icon")
        .accessibilityHint("Opens the emoji picker to set or change an optional deck icon")
        .accessibilityIdentifier(buttonIdentifier)
        .background {
            if isEditingEmoji {
                EmojiKeyboardField(
                    icon: $icon,
                    isFocused: $isEditingEmoji,
                    onReturn: onReturn,
                    onFocusFailed: {
                        showFallbackPicker = true
                    },
                    onRequestFallbackPicker: {
                        showFallbackPicker = true
                    }
                )
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .contextMenu {
            Button {
                isEditingEmoji = false
                showFallbackPicker = true
            } label: {
                Label("Browse Emojis", systemImage: "face.smiling")
            }

            if normalizedIcon != nil {
                Button(role: .destructive) {
                    icon = nil
                    isEditingEmoji = false
                    UIAccessibility.post(notification: .announcement, argument: "Deck icon removed")
                } label: {
                    Label("Remove Icon", systemImage: "trash")
                }
            }
        }
        .popover(isPresented: $showFallbackPicker) {
            DeckEmojiFallbackPickerView(
                icon: $icon,
                onSelect: { emoji in
                    icon = emoji
                    UIAccessibility.post(
                        notification: .announcement,
                        argument: "Selected deck icon \(emoji)"
                    )
                },
                onRemove: {
                    icon = nil
                    UIAccessibility.post(notification: .announcement, argument: "Deck icon removed")
                },
                onSwitchToKeyboard: EmojiKeyboardTextField.hasSystemEmojiKeyboard ? {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(250))
                        isEditingEmoji = true
                    }
                } : nil
            )
        }
    }
}

/// Shared inline Deck row `[icon badge] [Deck name TextField] [× clear button]`
/// used in `NewDeckSheet` and `DeckOptionsSheet`.
struct DeckNameIconRow: View {
    @Binding var name: String
    @Binding var icon: String?
    let placeholder: String
    var hasSubdecks: Bool = false
    var iconButtonIdentifier: String = "deck.iconButton"
    var nameFieldIdentifier: String = "deck.nameField"
    var clearButtonIdentifier: String = "deck.clearIconButton"
    var onSubmitName: (() -> Void)? = nil

    @State private var isEditingEmoji: Bool = false
    @FocusState private var isNameFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            DeckEmojiPickerButton(
                icon: $icon,
                isEditingEmoji: $isEditingEmoji,
                hasSubdecks: hasSubdecks,
                buttonIdentifier: iconButtonIdentifier,
                onReturn: {
                    isEditingEmoji = false
                    isNameFocused = true
                }
            )

            TextField(placeholder, text: $name)
                .foregroundStyle(RemColor.text)
                .focused($isNameFocused)
                .submitLabel(.done)
                .accessibilityIdentifier(nameFieldIdentifier)
                .onSubmit {
                    onSubmitName?()
                }

            if DeckIconInput.normalized(icon) != nil {
                Button {
                    icon = nil
                    isEditingEmoji = false
                    UIAccessibility.post(notification: .announcement, argument: "Deck icon removed")
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(RemColor.faint)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel("Clear deck icon")
                .accessibilityIdentifier(clearButtonIdentifier)
            }
        }
        .onChange(of: isNameFocused) { _, focused in
            if focused && isEditingEmoji {
                isEditingEmoji = false
            }
        }
        .onChange(of: isEditingEmoji) { _, editing in
            if editing && isNameFocused {
                isNameFocused = false
            }
        }
    }
}
