import SwiftUI

/// Calm, native Quiet Paper StoreKit 2 paywall sheet for rem Premium ($4.99/year).
struct PremiumPaywallSheet: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Header
                    HStack(spacing: 12) {
                        RemLogoBadge(size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("rem Premium")
                                .font(.title3.weight(.bold))
                                .tracking(-0.3)
                                .foregroundStyle(RemColor.text)
                            Text("Managed Cloud Sync across all your devices")
                                .font(.footnote)
                                .foregroundStyle(RemColor.muted)
                        }
                    }

                    // Benefits list
                    VStack(alignment: .leading, spacing: 10) {
                        benefitRow("Sync Mac, Linux, Windows, CLI, iPhone & iPad")
                        benefitRow("Isolated per-user sync & 500 MB image storage")
                        benefitRow("All local features stay free · Cancel anytime")
                    }
                    .padding(.vertical, 2)

                    // Annual plan card
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("rem Premium Annual")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(RemColor.text)
                            Text("Auto-renews yearly · Cancel anytime")
                                .font(.caption)
                                .foregroundStyle(RemColor.muted)
                        }
                        Spacer()
                        if let price = appState.storeKit.localizedPrice {
                            Text("\(price)/yr")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(RemColor.accent)
                        } else if appState.storeKit.isLoadingProduct {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Unavailable")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(RemColor.muted)
                        }
                    }
                    .padding(14)
                    .background(RemColor.accentTint)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(RemColor.accent, lineWidth: 1.5)
                    )

                    // Subscribe CTA
                    Button {
                        Task {
                            if appState.storeKit.product == nil {
                                await appState.storeKit.loadProducts()
                                guard appState.storeKit.product != nil else { return }
                            }
                            let purchased = await appState.purchasePremiumViaApple()
                            if purchased {
                                dismiss()
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if appState.storeKit.isPurchasing || appState.storeKit.isLoadingProduct {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(subscribeButtonTitle)
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .controlSize(.large)
                    .tint(RemColor.accent)
                    .frame(maxWidth: horizontalSizeClass == .regular ? 360 : .infinity)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .hoverEffect()
                    .disabled(
                        appState.storeKit.isPurchasing
                            || appState.storeKit.isRestoring
                            || appState.storeKit.isLoadingProduct
                    )

                    if let err = appState.storeKit.lastError, !err.isEmpty {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(RemColor.again)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // Auto-renewal disclosure (App Store Guideline 3.1.2(c))
                    Text("Payment is charged to your Apple Account at confirmation of purchase. Subscription automatically renews annually unless canceled at least 24 hours before the end of the current period. Manage or cancel anytime in App Store Account Settings.")
                        .font(.caption2)
                        .foregroundStyle(RemColor.muted)
                        .lineSpacing(2)

                    // Restore / Privacy / Terms links
                    HStack(spacing: 12) {
                        Spacer()
                        Button {
                            Task {
                                let restored = await appState.restoreApplePurchases()
                                if restored {
                                    dismiss()
                                }
                            }
                        } label: {
                            if appState.storeKit.isRestoring {
                                ProgressView().controlSize(.mini)
                            } else {
                                Text("Restore Purchases")
                            }
                        }
                        .hoverEffect(.highlight)
                        .disabled(appState.storeKit.isPurchasing || appState.storeKit.isRestoring)

                        Text("·").foregroundStyle(RemColor.borderStrong)
                        Link("Privacy Policy", destination: RemDocs.privacyPolicyURL)
                            .hoverEffect(.highlight)
                        Text("·").foregroundStyle(RemColor.borderStrong)
                        Link("Terms of Use", destination: RemDocs.termsOfUseURL)
                            .hoverEffect(.highlight)
                        Spacer()
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RemColor.muted)
                    .padding(.top, 2)
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(RemColor.bg)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .foregroundStyle(.primary)
                    }
                    .accessibilityLabel("Close")
                    .keyboardShortcut(.escape, modifiers: [])
                }
            }
            .task {
                await appState.storeKit.loadProducts()
            }
        }
        .tint(RemColor.accent)
        .remToastOverlay(appState: appState)
        .remPaywallPresentationSizing()
    }

    private var subscribeButtonTitle: String {
        if appState.storeKit.isPurchasing {
            return "Completing purchase…"
        }
        if appState.storeKit.isLoadingProduct {
            return "Loading plan…"
        }
        if let price = appState.storeKit.localizedPrice {
            return "Upgrade to Premium · \(price)/year"
        }
        return "Retry loading plan"
    }

    private func benefitRow(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: "checkmark")
                .font(.caption.weight(.bold))
                .foregroundStyle(RemColor.good)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(RemColor.text)
        }
    }
}

private extension View {
    @ViewBuilder
    func remPaywallPresentationSizing() -> some View {
        if #available(iOS 18.0, *) {
            self.presentationSizing(.form)
        } else {
            self
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
}
