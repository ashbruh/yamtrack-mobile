import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            if model.isSignedIn {
                MainTabView()
                    .transition(.opacity)
            } else {
                LoginView()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: model.isSignedIn)
        .overlay(alignment: .top) { ToastOverlay() }
        .tint(Color.accentColor)
    }
}

struct MainTabView: View {
    @Environment(AppModel.self) private var model

    private var selection: Binding<AppTab> {
        Binding(
            get: { model.selectedTab },
            set: { newValue in
                if newValue == model.selectedTab {
                    // Tapping the current tab pops back to its root.
                    model.popToRoot(newValue)
                }
                model.selectedTab = newValue
            }
        )
    }

    var body: some View {
        TabView(selection: selection) {
            stack(.home) { HomeView() }
                .tabItem { Label("Up Next", systemImage: "play.square.stack") }
                .tag(AppTab.home)
            stack(.calendar) { CalendarView() }
                .tabItem { Label("Calendar", systemImage: "calendar") }
                .tag(AppTab.calendar)
            stack(.search) { SearchView() }
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
                .tag(AppTab.search)
            stack(.library) { LibraryView() }
                .tabItem { Label("Library", systemImage: "books.vertical") }
                .tag(AppTab.library)
            stack(.more) { MoreView() }
                .tabItem { Label("More", systemImage: "ellipsis.circle") }
                .tag(AppTab.more)
        }
    }

    private func stack<Content: View>(_ tab: AppTab, @ViewBuilder content: () -> Content) -> some View {
        @Bindable var model = model
        return NavigationStack(path: Binding(
            get: { model.paths[tab] ?? [] },
            set: { model.paths[tab] = $0 }
        )) {
            content().withRoutes()
        }
    }
}

extension View {
    func withRoutes() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .media(let ref):
                MediaDetailView(ref: ref)
            case .season(let ref, let number):
                SeasonDetailView(ref: ref, seasonNumber: number)
            case .episode(let ref, let season, let episode):
                EpisodeDetailView(ref: ref, seasonNumber: season, episodeNumber: episode)
            case .list(let info):
                ListDetailView(info: info)
            case .lists:
                ListsView()
            case .statistics:
                StatisticsView()
            case .notificationSettings:
                NotificationSettingsView()
            case .history(let ref, let type):
                HistoryView(ref: ref, type: type)
            case .library(let type):
                LibraryListView(type: type)
            }
        }
    }
}
