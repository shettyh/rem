import Observation
import SwiftUI
import UIKit

struct ShareDraftImage: Identifiable, Sendable {
    let id = UUID()
    let data: Data
    let mimeType: String
    let altText: String?
    let preview: UIImage
}

@Observable
@MainActor
final class ShareCaptureViewModel {
    var decks: [SharedDeckOption] = []
    var selectedDeckId: String?
    var front: String = ""
    var back: String = ""
    var sourceURL: String?
    var sourceTitle: String?
    var includeSourceLink: Bool = true
    var images: [ShareDraftImage] = []
    var imagePlacement: ShareAttachmentPlacement = .front
    var isExtracting: Bool = true
    var isSaving: Bool = false
    var didSave: Bool = false
    var errorMessage: String?
    var noticeMessage: String?

    var selectedDeck: SharedDeckOption? {
        decks.first(where: { $0.id == selectedDeckId })
    }

    var canSave: Bool {
        let hasText = !front.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return (hasText || !images.isEmpty) && !isSaving && !didSave && !isExtracting
    }
}

/// Compact Quiet Paper Share Sheet capture composer designed for two-tap deck selection + save.
struct ShareCaptureView: View {
    @Bindable var model: ShareCaptureViewModel
    let onCancel: () -> Void
    let onSave: () -> Void

    private var sharedPreferredColorScheme: ColorScheme? {
        switch RemAppGroup.sharedDefaults?.string(forKey: RemAppGroup.appearanceKey) {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let errorMessage = model.errorMessage {
                        Text(errorMessage)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(RemSharedColor.danger)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RemSharedColor.againBg)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else if let noticeMessage = model.noticeMessage,
                              !model.isExtracting,
                              !model.canSave
                    {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "info.circle")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(RemSharedColor.muted)
                                .padding(.top, 1)
                            Text(noticeMessage)
                                .font(.footnote)
                                .foregroundStyle(RemSharedColor.muted)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RemSharedColor.bgInset)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    if model.isExtracting {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Preparing capture…")
                                .font(.subheadline)
                                .foregroundStyle(RemSharedColor.muted)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 36)
                    } else {
                        cardFields
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 24)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(RemSharedColor.bg)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel, action: onCancel)
                        .foregroundStyle(.primary)
                        .disabled(model.isSaving || model.didSave)
                        .keyboardShortcut(.escape, modifiers: [])
                }
                ToolbarItem(placement: .principal) {
                    deckPickerPill
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: onSave) {
                        if model.didSave {
                            Image(systemName: "checkmark")
                                .fontWeight(.bold)
                        } else {
                            Text(model.isSaving ? "Saving…" : "Save")
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(!model.canSave)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .tint(RemSharedColor.accent)
        .preferredColorScheme(sharedPreferredColorScheme)
    }

    @ViewBuilder
    private var deckPickerPill: some View {
        if model.decks.isEmpty {
            HStack(spacing: 6) {
                RemSharedLogoMark(size: 15)
                Text("Inbox")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(RemSharedColor.text)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(RemSharedColor.bgInset)
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(RemSharedColor.border, lineWidth: 1))
        } else {
            Menu {
                ForEach(model.decks) { deck in
                    Button {
                        model.selectedDeckId = deck.id
                    } label: {
                        let path = RemAppGroup.formatDeckDisplayPath(deck.name)
                        let trimmedIcon = deck.icon?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let hasIcon = trimmedIcon?.isEmpty == false
                        let label = hasIcon ? "\(trimmedIcon!) \(path)" : path
                        if deck.id == model.selectedDeckId {
                            Label(label, systemImage: "checkmark")
                        } else if hasIcon {
                            Text(label)
                        } else {
                            Label(path, systemImage: "rectangle.stack")
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    DeckIconView(
                        icon: model.selectedDeck?.icon,
                        size: 13,
                        slotWidth: nil,
                        fallbackColor: RemSharedColor.muted
                    )
                    Text(model.selectedDeck.map { RemAppGroup.formatDeckDisplayPath($0.name) } ?? "Select deck")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(RemSharedColor.text)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(RemSharedColor.muted)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5.5)
                .background(RemSharedColor.bgInset)
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(RemSharedColor.border, lineWidth: 1))
            }
        }
    }

    private var cardFields: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("FRONT")
                    .font(.caption2.weight(.bold))
                    .tracking(0.8)
                    .foregroundStyle(RemSharedColor.faint)

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $model.front)
                        .font(.body)
                        .foregroundStyle(RemSharedColor.text)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 84)
                        .padding(10)

                    if model.front.isEmpty {
                        Text("What do you want to remember?")
                            .font(.body)
                            .foregroundStyle(RemSharedColor.faint)
                            .padding(.top, 18)
                            .padding(.leading, 15)
                            .allowsHitTesting(false)
                    }
                }
                .background(RemSharedColor.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(RemSharedColor.border, lineWidth: 1)
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("BACK (OPTIONAL)")
                    .font(.caption2.weight(.bold))
                    .tracking(0.8)
                    .foregroundStyle(RemSharedColor.faint)

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $model.back)
                        .font(.subheadline)
                        .foregroundStyle(RemSharedColor.text)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 74)
                        .padding(10)

                    if model.back.isEmpty {
                        Text("Optional answer or notes…")
                            .font(.subheadline)
                            .foregroundStyle(RemSharedColor.faint)
                            .padding(.top, 18)
                            .padding(.leading, 15)
                            .allowsHitTesting(false)
                    }
                }
                .background(RemSharedColor.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(RemSharedColor.border, lineWidth: 1)
                )
            }

            if !model.images.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(model.images.count == 1 ? "ATTACHED IMAGE" : "ATTACHED IMAGES")
                            .font(.caption2.weight(.bold))
                            .tracking(0.8)
                            .foregroundStyle(RemSharedColor.faint)
                        Spacer()
                        Picker("Placement", selection: $model.imagePlacement) {
                            Text("Front").tag(ShareAttachmentPlacement.front)
                            Text("Back").tag(ShareAttachmentPlacement.back)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 140)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(model.images) { item in
                                ZStack(alignment: .topTrailing) {
                                    Image(uiImage: item.preview)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 72, height: 72)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(RemSharedColor.borderStrong, lineWidth: 1)
                                        )

                                    Button {
                                        model.images.removeAll { $0.id == item.id }
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(RemSharedColor.onAccent)
                                            .frame(width: 24, height: 24)
                                            .background(Color.black.opacity(0.68))
                                            .clipShape(Circle())
                                            .contentShape(Circle())
                                    }
                                    .offset(x: 6, y: -6)
                                    .accessibilityLabel("Remove image")
                                }
                                .padding(.top, 6)
                                .padding(.trailing, 6)
                            }
                        }
                    }
                }
            }

            if let sourceURL = model.sourceURL, model.includeSourceLink {
                HStack(spacing: 8) {
                    Image(systemName: "link")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RemSharedColor.accent)
                    Text(URL(string: sourceURL)?.host ?? sourceURL)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(RemSharedColor.muted)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        model.includeSourceLink = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(RemSharedColor.faint)
                            .padding(4)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove source link")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RemSharedColor.bgInset)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Text("Captured offline into rem · syncs next time you open the app.")
                .font(.caption)
                .foregroundStyle(RemSharedColor.faint)
                .padding(.top, 2)
        }
    }
}
