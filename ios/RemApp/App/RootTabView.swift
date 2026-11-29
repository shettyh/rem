import SwiftUI

/// Adaptive native iOS `TabView` with 4 primary tabs (`Today`, `Decks`, `Stats`, `Settings`)
/// plus a dedicated `Search` tab using `Tab(role: .search)` on iOS 18+.
/// `.tabViewStyle(.sidebarAdaptable)` keeps the bottom tab bar in `.compact` width
/// (iPhone & folded 5.4" iPhone Duo) and adapts to floating tabs / sidebar in `.regular` width
/// (iPad & unfolded 7.6" iPhone Duo) without tearing down tab or review state across transitions.
/// Quick Capture (`+`) lives in the native navigation bar toolbar.
struct RootTabView: View {
    @Bindable var appState: AppState

    var body: some View {
        Group {
            if #available(iOS 18.0, *) {
                TabView(selection: $appState.selectedTab) {
                    Tab("Today", systemImage: "calendar", value: RemTab.today) {
                        TodayView(appState: appState)
                    }

                    Tab("Decks", systemImage: "rectangle.stack", value: RemTab.decks) {
                        DecksView(appState: appState)
                    }

                    Tab("Stats", systemImage: "chart.bar", value: RemTab.stats) {
                        StatsView(appState: appState)
                    }

                    Tab("Settings", systemImage: "gearshape", value: RemTab.settings) {
                        SettingsView(appState: appState)
                    }

                    Tab(value: RemTab.search, role: .search) {
                        SearchView(appState: appState)
                    }
                }
                .tabViewStyle(.sidebarAdaptable)
                .modifier(SearchTabActivationModifier())
            } else {
                TabView(selection: $appState.selectedTab) {
                    TodayView(appState: appState)
                        .tabItem {
                            Label("Today", systemImage: "calendar")
                        }
                        .tag(RemTab.today)

                    DecksView(appState: appState)
                        .tabItem {
                            Label("Decks", systemImage: "rectangle.stack")
                        }
                        .tag(RemTab.decks)

                    StatsView(appState: appState)
                        .tabItem {
                            Label("Stats", systemImage: "chart.bar")
                        }
                        .tag(RemTab.stats)

                    SettingsView(appState: appState)
                        .tabItem {
                            Label("Settings", systemImage: "gearshape")
                        }
                        .tag(RemTab.settings)

                    SearchView(appState: appState)
                        .tabItem {
                            Label("Search", systemImage: "magnifyingglass")
                        }
                        .tag(RemTab.search)
                }
            }
        }
        .tint(RemColor.accent)
    }
}

private struct SearchTabActivationModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.tabViewSearchActivation(.searchTabSelection)
        } else {
            content
        }
    }
}
