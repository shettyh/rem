import SwiftUI

struct NewDeckSheet: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var icon: String? = nil
    @State private var isSaving: Bool = false

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DeckNameIconRow(
                        name: $name,
                        icon: $icon,
                        placeholder: "e.g. Spanish::Verbs, Rust…",
                        iconButtonIdentifier: "newDeck.iconButton",
                        nameFieldIdentifier: "newDeck.nameField",
                        clearButtonIdentifier: "newDeck.clearIconButton",
                        onSubmitName: {
                            if canSave {
                                createDeck()
                            }
                        }
                    )
                } header: {
                    Text("Deck")
                } footer: {
                    Text("Tap the icon to add an optional emoji. Use :: for nested subdecks.")
                }

                Section {
                    Button {
                        appState.requestDeckImport(.apkg)
                    } label: {
                        HStack {
                            Label("Import Anki deck (.apkg)", systemImage: "tray.and.arrow.down")
                                .foregroundStyle(RemColor.text)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(RemColor.faint)
                        }
                    }
                    .disabled(isSaving || !appState.canRequestDeckImport)
                    .hoverEffect(.highlight)

                    Button {
                        appState.requestDeckImport(.backup)
                    } label: {
                        HStack {
                            Label("Import backup (JSON)", systemImage: "square.and.arrow.down")
                                .foregroundStyle(RemColor.text)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(RemColor.faint)
                        }
                    }
                    .disabled(isSaving || !appState.canRequestDeckImport)
                    .hoverEffect(.highlight)
                } header: {
                    Text("Or Import")
                } footer: {
                    Text("Import decks, cloze cards, LaTeX, media, and review history from Anki, or restore a rem JSON backup.")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("newDeck.form")
            .navigationTitle("New Deck")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .foregroundStyle(.primary)
                        .keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Creating…" : "Create") {
                        createDeck()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityIdentifier("newDeck.createButton")
                }
            }
        }
        .tint(RemColor.accent)
        .remToastOverlay(appState: appState)
        .modifier(NewDeckSheetPresentationModifier())
    }

    private func createDeck() {
        guard canSave else { return }
        isSaving = true
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedIcon = DeckIconInput.normalized(icon)
        Task {
            let created = await appState.createDeck(
                name: trimmed,
                icon: normalizedIcon
            )
            isSaving = false
            if created != nil {
                dismiss()
            }
        }
    }
}

private struct NewDeckSheetPresentationModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .presentationSizing(.form)
                .presentationDragIndicator(.visible)
        } else {
            content
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
    }
}
