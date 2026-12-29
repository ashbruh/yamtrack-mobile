import SwiftUI
import UserNotifications

struct MoreView: View {
    @Environment(AppModel.self) private var model
    @Environment(NotificationScheduler.self) private var scheduler
    @State private var confirmSignOut = false

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    ZStack {
                        Circle().fill(Color.accentColor.gradient)
                        Text(String(model.user?.username.prefix(1) ?? "?").uppercased())
                            .font(.title2.weight(.bold)).foregroundStyle(.white)
                    }
                    .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.user?.username ?? "Signed in").font(.headline)
                        Text(hostText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if let v = model.user?.yamtrackVersion {
                            Text("Yamtrack \(v) · API \(model.user?.apiVersion ?? "?")").font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Library") {
                NavigationLink(value: Route.lists) { Label("Lists", systemImage: "list.bullet.rectangle.portrait") }
                NavigationLink(value: Route.statistics) { Label("Statistics", systemImage: "chart.pie") }
                ForEach(model.browsableTypes.filter { !MediaType.primary.contains($0) }) { type in
                    NavigationLink(value: Route.library(type)) { Label(type.pluralLabel, systemImage: type.symbol) }
                }
            }

            Section("Notifications") {
                NavigationLink(value: Route.notificationSettings) {
                    HStack {
                        Label("New Episode Alerts", systemImage: "bell.badge")
                        Spacer()
                        Text(alertSummary).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Section("About") {
                LabeledContent("App Version", value: Bundle.main.appVersion)
                if let tz = model.user?.timezone { LabeledContent("Server Time Zone", value: tz) }
                Link(destination: URL(string: "https://github.com/FuzzyGrim/Yamtrack")!) {
                    Label("Yamtrack on GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                }
            }

            Section {
                Button("Clear Image & Data Cache") {
                    Task {
                        await ResponseCache.shared.clear()
                        await MetadataCache.shared.clear()
                        URLCache.shared.removeAllCachedResponses()
                        model.show(.success, "Cache cleared")
                    }
                }
                Button("Sign Out", role: .destructive) { confirmSignOut = true }
            }
        }
        .navigationTitle("More")
        .confirmationDialog("Sign out of Yamtrack?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive) { model.signOut() }
        } message: {
            Text("Scheduled episode alerts will be removed from this device.")
        }
        .task { await scheduler.updateAuthorization() }
    }

    private var hostText: String {
        APIClient.normalize(model.serverAddress)?.host() ?? model.serverAddress
    }

    private var alertSummary: String {
        switch scheduler.authorization {
        case .denied: return "Off in Settings"
        case .notDetermined: return "Not set up"
        default:
            return NotificationPreferences.shared.enabled ? "\(scheduler.scheduled.count) scheduled" : "Off"
        }
    }
}

struct NotificationSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(NotificationPreferences.self) private var prefs
    @Environment(NotificationScheduler.self) private var scheduler
    @Environment(\.openURL) private var openURL

    var body: some View {
        @Bindable var prefs = prefs
        List {
            if scheduler.authorization == .denied {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Notifications are turned off for Yamtrack", systemImage: "bell.slash.fill")
                            .font(.headline).foregroundStyle(.orange)
                        Text("Allow notifications in iOS Settings so you're alerted the moment new episodes air.")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section {
                Toggle("New Episode Alerts", isOn: $prefs.enabled)
            } footer: {
                Text("Yamtrack knows the exact minute episodes air (from TVMaze and AniList). The app schedules alerts on this device for that moment, so they arrive on time even if the app is closed.")
            }

            if prefs.enabled {
                Section("Alert Me For") {
                    Toggle(isOn: $prefs.notifyTV) { Label("TV Shows", systemImage: MediaType.tv.symbol) }
                    Toggle(isOn: $prefs.notifyAnime) { Label("Anime", systemImage: MediaType.anime.symbol) }
                    Toggle(isOn: $prefs.notifyMovies) { Label("Movie Releases", systemImage: MediaType.movie.symbol) }
                }

                Section {
                    Toggle("Include “Planning”", isOn: $prefs.includePlanning)
                    Toggle("Include “Completed” shows", isOn: $prefs.includeCompleted)
                } header: {
                    Text("Which Titles")
                } footer: {
                    Text("Everything you're watching is always included. Paused and dropped titles never alert. You can also mute individual shows from their page.")
                }

                Section("Timing") {
                    Picker("Alert", selection: $prefs.leadMinutes) {
                        Text("When it airs").tag(0)
                        Text("5 min before").tag(5)
                        Text("15 min before").tag(15)
                        Text("30 min before").tag(30)
                        Text("1 hour before").tag(60)
                    }
                    Picker("Unknown air time", selection: $prefs.unknownTime) {
                        ForEach(NotificationPreferences.UnknownTimePolicy.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Show poster in alert", isOn: $prefs.attachPosters)
                }

                if !prefs.muted.isEmpty {
                    Section("Muted") {
                        ForEach(prefs.muted.sorted(), id: \.self) { key in
                            HStack {
                                Text(mutedTitle(key)).lineLimit(1)
                                Spacer()
                                Button("Unmute") { prefs.muted.remove(key); prefs.mutedTitles[key] = nil }
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                }

                Section {
                    if scheduler.scheduled.isEmpty {
                        Text(scheduler.isRefreshing ? "Updating…" : "No upcoming episodes in the next 3 weeks.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(scheduler.scheduled.prefix(25)) { alert in
                        HStack(spacing: 10) {
                            PosterView(url: URL.poster(alert.image), width: 30, cornerRadius: 4)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(alert.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(alert.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(alert.fireDate.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                                    .font(.caption.monospacedDigit())
                                Text(Formatters.countdown(to: alert.fireDate)).font(.caption2).foregroundStyle(.orange)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Scheduled (\(scheduler.scheduled.count))")
                        Spacer()
                        if scheduler.isRefreshing { ProgressView().controlSize(.mini) }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if let last = scheduler.lastRefresh {
                            Text("Last synced \(Formatters.relative(last)). The schedule refreshes whenever you open the app and periodically in the background.")
                        }
                        if let err = scheduler.lastError { Text("Last error: \(err)").foregroundStyle(.red) }
                    }
                }

                Section {
                    Button { Task { await scheduler.refresh(reason: "manual") } } label: {
                        Label("Sync Schedule Now", systemImage: "arrow.clockwise")
                    }
                    Button { Task { await scheduler.sendTest() } } label: {
                        Label("Send Test Notification", systemImage: "bell.and.waves.left.and.right")
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Backup: server push via ntfy", systemImage: "antenna.radiowaves.left.and.right").font(.subheadline.weight(.semibold))
                        Text("For an extra safety net, enable Yamtrack's built-in Apprise notifications with an ntfy URL (Yamtrack → Settings → Notifications). The setup guide that came with this app walks through it.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .navigationTitle("Alerts")
        .task {
            await scheduler.updateAuthorization()
            if scheduler.authorization == .notDetermined { await scheduler.requestAuthorization() }
            await scheduler.refresh(reason: "settings")
        }
        .onChange(of: prefs.enabled) { reschedule() }
        .onChange(of: prefs.notifyTV) { reschedule() }
        .onChange(of: prefs.notifyAnime) { reschedule() }
        .onChange(of: prefs.notifyMovies) { reschedule() }
        .onChange(of: prefs.includePlanning) { reschedule() }
        .onChange(of: prefs.includeCompleted) { reschedule() }
        .onChange(of: prefs.leadMinutes) { reschedule() }
        .onChange(of: prefs.unknownTime) { reschedule() }
        .onChange(of: prefs.attachPosters) { reschedule() }
        .onChange(of: prefs.muted) { reschedule() }
    }

    private func reschedule() {
        Task { await scheduler.refresh(reason: "prefs") }
    }

    private func mutedTitle(_ key: String) -> String {
        // key = source:type:id; show a friendlier label when we know the title.
        if let title = prefs.mutedTitles[key] { return title }
        let parts = key.split(separator: ":")
        return parts.count == 3 ? "\(parts[1].capitalized) #\(parts[2]) (\(parts[0].uppercased()))" : key
    }
}

extension Bundle {
    var appVersion: String {
        let v = infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let b = infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }
}
