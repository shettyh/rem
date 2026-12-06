import SwiftUI
import UIKit

/// Validation, single-grapheme extraction, and patch helpers matching `rem-core`'s `validate_deck_icon`.
enum DeckIconInput {
    static let maxUtf8Bytes = 32

    /// Returns whether `raw` (after trimming whitespace/newlines) is a valid single-grapheme deck icon:
    /// non-empty, <= 32 UTF-8 bytes, no Unicode control scalars, and exactly 1 extended grapheme cluster.
    static func isValidIcon(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= maxUtf8Bytes,
              trimmed.count == 1
        else {
            return false
        }
        return !trimmed.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// Normalizes a stored or draft optional icon string (treating blank/whitespace as `nil`).
    static func normalized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Extracts the latest valid single extended grapheme cluster from user input (e.g. an emoji keyboard tap,
    /// pasted text, or hardware keyboard input), ignoring whitespace, control characters, and oversized graphemes.
    static func extractSingleIcon(from raw: String) -> String? {
        for character in raw.reversed() {
            let candidate = String(character).trimmingCharacters(in: .whitespacesAndNewlines)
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
}

/// Lightweight `UITextField` wrapper that prefers the native iOS system `emoji` keyboard
/// (`UITextInputMode.primaryLanguage == "emoji"`), giving Apple's native emoji search, recents,
/// and full catalog with zero third-party dependencies while still accepting typed/pasted graphemes.
struct EmojiKeyboardField: UIViewRepresentable {
    @Binding var icon: String?
    @Binding var isFocused: Bool
    var onReturn: (() -> Void)? = nil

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
        field.accessibilityIdentifier = "deckEmoji.inputField"
        field.accessibilityLabel = "Deck emoji input"
        field.delegate = context.coordinator
        field.addTarget(
            context.coordinator,
            action: #selector(Coordinator.textDidChange(_:)),
            for: .editingChanged
        )

        let coordinator = context.coordinator
        field.onDeleteBackward = { [weak coordinator] in
            coordinator?.handleDeleteBackward()
        }
        field.onMovedToWindow = { [weak field, weak coordinator] in
            guard let field, let coordinator else { return }
            coordinator.focusIfNeeded(field)
        }
        return field
    }

    func updateUIView(_ uiView: UITextField, context: Context) {
        context.coordinator.parent = self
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
        if uiView.isFirstResponder {
            uiView.resignFirstResponder()
        }
    }

    private final class EmojiKeyboardTextField: UITextField {
        var onDeleteBackward: (() -> Void)?
        var onMovedToWindow: (() -> Void)?

        // UIKit requires a non-nil `textInputContextIdentifier` to query `textInputMode`
        // when activating the keyboard.
        override var textInputContextIdentifier: String? { "" }

        override var textInputMode: UITextInputMode? {
            if let emojiMode = UITextInputMode.activeInputModes.first(where: { $0.primaryLanguage == "emoji" }) {
                return emojiMode
            }
            return super.textInputMode
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                onMovedToWindow?()
            }
        }

        override func deleteBackward() {
            onDeleteBackward?()
            super.deleteBackward()
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: EmojiKeyboardField
        private var didRequestFocusInCurrentCycle = false

        init(parent: EmojiKeyboardField) {
            self.parent = parent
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
                _ = textField.becomeFirstResponder()
            }
        }

        @objc func textDidChange(_ textField: UITextField) {
            // Wait for IME composition (e.g. CJK) to commit before extracting a single grapheme.
            guard textField.markedTextRange == nil else { return }
            let raw = textField.text ?? ""
            guard !raw.isEmpty else { return }
            if let extracted = DeckIconInput.extractSingleIcon(from: raw) {
                parent.icon = extracted
            }
            textField.text = ""
        }

        func handleDeleteBackward() {
            Task { @MainActor [weak self] in
                self?.parent.icon = nil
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

/// Tappable deck icon badge that opens the native iOS emoji keyboard when activated.
struct DeckEmojiPickerButton: View {
    @Binding var icon: String?
    @Binding var isEditingEmoji: Bool
    var hasSubdecks: Bool = false
    var buttonIdentifier: String = "deck.iconButton"
    var onReturn: (() -> Void)? = nil

    private var normalizedIcon: String? {
        DeckIconInput.normalized(icon)
    }

    var body: some View {
        ZStack {
            Button {
                isEditingEmoji = true
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isEditingEmoji ? RemColor.accentTint : RemColor.bgInset)
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            isEditingEmoji ? RemColor.accent : RemColor.border,
                            lineWidth: isEditingEmoji ? 1.5 : 0.75
                        )

                    if let emoji = normalizedIcon {
                        Text(emoji)
                            .font(.system(size: 20))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    } else {
                        Image(systemName: hasSubdecks ? "folder" : "rectangle.stack")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(isEditingEmoji ? RemColor.accent : RemColor.muted)
                    }
                }
                .frame(width: 36, height: 36)
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityLabel(normalizedIcon.map { "Deck icon \($0)" } ?? "Choose deck icon")
            .accessibilityHint("Opens the emoji keyboard to pick an optional deck icon")
            .accessibilityIdentifier(buttonIdentifier)

            if isEditingEmoji {
                EmojiKeyboardField(
                    icon: $icon,
                    isFocused: $isEditingEmoji,
                    onReturn: onReturn
                )
                .frame(width: 36, height: 36)
                .opacity(0.02)
            }
        }
        .frame(width: 36, height: 36)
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
        HStack(spacing: 10) {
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
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(RemColor.faint)
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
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
