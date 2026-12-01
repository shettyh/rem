import SwiftUI

struct FirstRunView: View {
    @Bindable var appState: AppState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        GeometryReader { proxy in
            let isRegular = horizontalSizeClass == .regular
            let isShortViewport = proxy.size.height < 720

            if isRegular {
                ScrollView {
                    VStack(spacing: 0) {
                        VStack(spacing: 0) {
                            RemLogoBadge(size: isShortViewport ? 44 : 56)
                                .padding(.bottom, isShortViewport ? 12 : 18)

                            Text("Welcome to rem.")
                                .font(isShortViewport ? .title.bold() : .largeTitle.bold())
                                .tracking(-0.6)
                                .foregroundStyle(RemColor.text)
                                .multilineTextAlignment(.center)
                                .padding(.bottom, isShortViewport ? 6 : 10)

                            Text("Calm, adaptive spaced repetition. Study offline anytime—sync across your devices whenever you want.")
                                .font(.body)
                                .foregroundStyle(RemColor.muted)
                                .multilineTextAlignment(.center)
                                .padding(.bottom, isShortViewport ? 20 : 32)
                        }
                        .frame(maxWidth: .infinity)

                        featureList(spacing: isShortViewport ? 14 : 20)
                            .padding(.bottom, isShortViewport ? 24 : 32)

                        actionButtons(spacing: isShortViewport ? 10 : 12, maxWidth: 320)
                    }
                    .frame(maxWidth: 440)
                    .padding(.horizontal, 24)
                    .padding(.vertical, isShortViewport ? 20 : 32)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .center)
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        RemLogoBadge(size: isShortViewport ? 46 : 52)
                            .padding(.top, isShortViewport ? 20 : 44)
                            .padding(.bottom, isShortViewport ? 16 : 22)

                        Text("Welcome to rem.")
                            .font(.largeTitle.bold())
                            .tracking(-0.6)
                            .foregroundStyle(RemColor.text)
                            .padding(.bottom, isShortViewport ? 8 : 10)

                        Text("Calm, adaptive spaced repetition. Study offline anytime—sync across your devices whenever you want.")
                            .font(.body)
                            .foregroundStyle(RemColor.muted)
                            .padding(.bottom, isShortViewport ? 22 : 32)

                        featureList(spacing: isShortViewport ? 16 : 22)
                    }
                    .frame(maxWidth: 520, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.bottom, isShortViewport ? 16 : 24)
                    .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
                .safeAreaInset(edge: .bottom) {
                    actionButtons(spacing: 12, maxWidth: 520)
                        .padding(.horizontal, 24)
                        .padding(.top, 12)
                        .padding(.bottom, isShortViewport ? 16 : 20)
                        .frame(maxWidth: .infinity)
                        .background(RemColor.bg)
                }
            }
        }
        .background(RemColor.bg)
        .tint(RemColor.accent)
    }

    private func featureList(spacing: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            featureRow(
                systemImage: "ipad.and.iphone",
                title: "Private & offline by default",
                subtitle: "Your cards live on this device. No account required."
            )
            featureRow(
                systemImage: "tray.and.arrow.down",
                title: "Import Anki decks",
                subtitle: "Bring .apkg decks with Cloze, Image Occlusion, LaTeX, audio, and review history."
            )
            featureRow(
                systemImage: "icloud",
                title: "Optional cloud sync",
                subtitle: "Keep decks, progress, and media in sync across desktop, CLI, iPhone, and iPad."
            )
        }
    }

    private func actionButtons(spacing: CGFloat, maxWidth: CGFloat) -> some View {
        VStack(spacing: spacing) {
            Button {
                appState.hasDismissedOnboarding = true
                appState.selectedTab = .today
                appState.showNewDeckSheet = true
            } label: {
                Text("Start locally")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .hoverEffect(.lift)

            Button {
                appState.hasDismissedOnboarding = true
                appState.selectedTab = .today
                appState.openSettings()
            } label: {
                Text("Sign in to rem Premium")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .hoverEffect(.lift)
        }
        .frame(maxWidth: maxWidth)
    }

    private func featureRow(systemImage: String, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(RemColor.accent)
                .frame(width: 32, alignment: .center)
                .padding(.top, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(RemColor.text)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(RemColor.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
