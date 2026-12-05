import SwiftUI

/// Unified adaptive 4-tab root navigation shell (`Today`, `Decks`, `Stats`, `Search`):
/// - iPhone / folded iPhone Duo / Slide Over (`.compact`): native floating Liquid Glass bottom
///   tab bar (`Today`, `Decks`, `Stats`) + detached `Search` pill with `.onScrollDown` minimization.
/// - iPad / unfolded iPhone Duo (`.regular`): native adaptive top tab bar / vertical rail with the
///   exact same 4 static tabs (never injecting unbounded dynamic deck tabs or `TabSection`).
/// - Settings is presented in a form-sized modal sheet triggered from the trailing toolbar gear
///   button (`RemSettingsToolbarButton`) or `⌘,`.
struct RootTabView: View {
    @Bindable var appState: AppState
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var totalDueCount: Int {
        Int(appState.todaySummary?.totalDue ?? 0)
    }

    static func formatDueBadge(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return count > 99 ? "99+" : "\(count)"
    }

    private var todayBadgeText: Text? {
        Self.formatDueBadge(totalDueCount).map(Text.init)
    }

    var body: some View {
        TabView(selection: $appState.selectedTab) {
            Tab("Today", systemImage: "calendar", value: RemTab.today) {
                TodayView(appState: appState)
            }
            .badge(todayBadgeText)
            .accessibilityIdentifier("tab.today")

            Tab("Decks", systemImage: "rectangle.stack", value: RemTab.decks) {
                DecksView(appState: appState)
            }
            .accessibilityIdentifier("tab.decks")

            Tab("Stats", systemImage: "chart.bar", value: RemTab.stats) {
                StatsView(appState: appState)
            }
            .accessibilityIdentifier("tab.stats")

            Tab(value: RemTab.search, role: .search) {
                SearchView(appState: appState)
            }
            .accessibilityIdentifier("tab.search")
        }
        .modifier(AdaptiveTabBarChromeModifier())
        .tint(RemColor.accent)
        .onAppear {
            if horizontalSizeClass == .compact {
                appState.syncForCompactWidth()
            } else if horizontalSizeClass == .regular {
                appState.syncForRegularWidth()
            }
        }
        .onChange(of: appState.selectedTab) { _, newTab in
            switch newTab {
            case .decks:
                if horizontalSizeClass == .regular {
                    appState.activeDeckId = appState.selectedDeckIdInDecksTab
                } else {
                    appState.activeDeckId = appState.compactDecksNavPath.last
                }
            case .stats:
                appState.activeDeckId = nil
            case .today, .search:
                // TodayView and SearchView manage their own pushed deck paths; clear stale
                // cross-tab deck selection when returning to their root screen.
                if appState.activeDeckId == appState.selectedDeckIdInDecksTab
                    || appState.activeDeckId == appState.compactDecksNavPath.last
                {
                    appState.activeDeckId = nil
                }
            }
        }
        .onChange(of: horizontalSizeClass) { _, newSizeClass in
            if newSizeClass == .compact {
                appState.syncForCompactWidth()
            } else if newSizeClass == .regular {
                appState.syncForRegularWidth()
            }
        }
        .sheet(isPresented: $appState.showSettingsSheet, onDismiss: {
            appState.handleRootModalDismissed()
        }) {
            SettingsView(appState: appState, showsDoneButton: true)
                .presentationSizing(.form)
                .remToastOverlay(appState: appState, enabled: true, bottomPadding: 16)
                .preferredColorScheme(appState.appearance.colorScheme)
        }
    }
}

// MARK: - Reusable Settings Toolbar Button

struct RemSettingsToolbarButton: View {
    let appState: AppState

    var body: some View {
        Button {
            appState.openSettings()
        } label: {
            Image(systemName: "gearshape")
        }
        .tint(.primary)
        .accessibilityLabel("Settings")
        .accessibilityIdentifier("toolbar.settingsButton")
    }
}

// MARK: - iOS 26+ Liquid Glass Tab Bar Chrome

private struct AdaptiveTabBarChromeModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .tabViewStyle(.sidebarAdaptable)
                .tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
                .tabViewStyle(.sidebarAdaptable)
        }
    }
}
