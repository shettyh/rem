import SwiftUI

struct NewDeckSheet: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var selectedColor: String = RemColor.deckPalette[0]
    @State private var isSaving: Bool = false

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("e.g. Spanish::Verbs, Rust…", text: $name)
                        .foregroundStyle(RemColor.text)
                        .submitLabel(.done)
                        .accessibilityIdentifier("newDeck.nameField")
                        .onSubmit {
                            if canSave {
                                createDeck()
                            }
                        }
                } header: {
                    Text("Deck Name")
                } footer: {
                    Text("Use :: to create nested subdecks (e.g. Medicine::Cardiology).")
                }

                Section("Color") {
                    HStack(spacing: 8) {
                        ForEach(RemColor.deckPalette, id: \.self) { hex in
                            let isSelected = selectedColor == hex
                            Button {
                                selectedColor = hex
                            } label: {
                                Circle()
                                    .fill(Color(hexString: hex))
                                    .frame(width: 30, height: 30)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(RemColor.text, lineWidth: isSelected ? 2.5 : 0)
                                            .padding(-4)
                                    )
                                    .frame(width: 44, height: 44)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.highlight)
                            .accessibilityLabel(RemColor.deckColorAccessibilityName(for: hex))
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 2)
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
        Task {
            let created = await appState.createDeck(
                name: trimmed,
                color: selectedColor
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
