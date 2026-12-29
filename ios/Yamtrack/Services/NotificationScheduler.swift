import Foundation
import UserNotifications
import BackgroundTasks
import Observation
import UIKit

/// User preferences for new-episode alerts (stored in UserDefaults).
@MainActor
@Observable
final class NotificationPreferences {
    static let shared = NotificationPreferences()

    enum UnknownTimePolicy: String, CaseIterable, Identifiable {
        case morning, skip
        var id: String { rawValue }
        var label: String { self == .morning ? "Notify at 9:00 AM" : "Don't notify" }
    }

    private let defaults = UserDefaults.standard

    var enabled: Bool { didSet { defaults.set(enabled, forKey: "notif.enabled") } }
    var notifyTV: Bool { didSet { defaults.set(notifyTV, forKey: "notif.tv") } }
    var notifyAnime: Bool { didSet { defaults.set(notifyAnime, forKey: "notif.anime") } }
    var notifyMovies: Bool { didSet { defaults.set(notifyMovies, forKey: "notif.movie") } }
    var includePlanning: Bool { didSet { defaults.set(includePlanning, forKey: "notif.planning") } }
    var includeCompleted: Bool { didSet { defaults.set(includeCompleted, forKey: "notif.completed") } }
    /// Minutes before air time (0 = exactly at air time).
    var leadMinutes: Int { didSet { defaults.set(leadMinutes, forKey: "notif.lead") } }
    var unknownTime: UnknownTimePolicy { didSet { defaults.set(unknownTime.rawValue, forKey: "notif.unknown") } }
    var attachPosters: Bool { didSet { defaults.set(attachPosters, forKey: "notif.posters") } }
    /// "source:type:mediaId" keys of shows the user muted.
    var muted: Set<String> { didSet { defaults.set(Array(muted), forKey: "notif.muted") } }
    /// Display titles for muted keys.
    var mutedTitles: [String: String] { didSet { defaults.set(mutedTitles, forKey: "notif.mutedTitles") } }

    private init() {
        defaults.register(defaults: [
            "notif.enabled": true, "notif.tv": true, "notif.anime": true, "notif.movie": false,
            "notif.planning": true, "notif.completed": true, "notif.lead": 0,
            "notif.unknown": UnknownTimePolicy.morning.rawValue, "notif.posters": true,
        ])
        enabled = defaults.bool(forKey: "notif.enabled")
        notifyTV = defaults.bool(forKey: "notif.tv")
        notifyAnime = defaults.bool(forKey: "notif.anime")
        notifyMovies = defaults.bool(forKey: "notif.movie")
        includePlanning = defaults.bool(forKey: "notif.planning")
        includeCompleted = defaults.bool(forKey: "notif.completed")
        leadMinutes = defaults.integer(forKey: "notif.lead")
        unknownTime = UnknownTimePolicy(rawValue: defaults.string(forKey: "notif.unknown") ?? "") ?? .morning
        attachPosters = defaults.bool(forKey: "notif.posters")
        muted = Set(defaults.stringArray(forKey: "notif.muted") ?? [])
        mutedTitles = (defaults.dictionary(forKey: "notif.mutedTitles") as? [String: String]) ?? [:]
    }

    static func muteKey(source: String, type: MediaType, mediaId: String) -> String {
        "\(source):\(type == .season ? MediaType.tv.rawValue : type.rawValue):\(mediaId)"
    }

    func isMuted(_ ref: MediaRef) -> Bool {
        muted.contains(Self.muteKey(source: ref.source, type: ref.mediaType, mediaId: ref.mediaId))
    }

    func toggleMute(_ ref: MediaRef, title: String? = nil) {
        let key = Self.muteKey(source: ref.source, type: ref.mediaType, mediaId: ref.mediaId)
        if muted.contains(key) {
            muted.remove(key)
            mutedTitles[key] = nil
        } else {
            muted.insert(key)
            if let t = title ?? ref.title { mutedTitles[key] = t }
        }
    }
}

/// Schedules local notifications at each episode's exact air time.
///
/// Yamtrack stores precise air timestamps (TVMaze for TV, AniList for anime).
/// iOS delivers a scheduled local notification at that exact second even when
/// the app is closed, so no push server is needed. The schedule is refreshed
/// whenever the app opens, after tracking changes, and via background refresh.
@MainActor
@Observable
final class NotificationScheduler: NSObject {
    static let shared = NotificationScheduler()

    static let refreshTaskID = "com.ahmedrazak.yamtrack.refresh"
    static let categoryEpisode = "YT_EPISODE"
    static let actionMarkWatched = "YT_MARK_WATCHED"
    static let actionMute = "YT_MUTE"
    private static let prefix = "yt-release-"
    /// iOS keeps at most 64 pending local notifications per app.
    private static let maxPending = 60
    private static let lookaheadDays = 21

    private(set) var lastRefresh: Date? = UserDefaults.standard.object(forKey: "notif.lastRefresh") as? Date
    private(set) var scheduled: [ScheduledAlert] = []
    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    private(set) var isRefreshing = false
    private(set) var lastError: String?

    private var pendingRefresh: Task<Void, Never>?

    struct ScheduledAlert: Identifiable, Hashable {
        let id: String
        let title: String
        let subtitle: String
        let fireDate: Date
        let timeKnown: Bool
        let image: String?
    }

    struct Group {
        var key: String
        var fireDate: Date
        var airDate: Date
        var timeKnown: Bool
        var events: [EventInfo]
    }

    // MARK: Setup

    func registerCategories() {
        let markWatched = UNNotificationAction(identifier: Self.actionMarkWatched, title: "Mark as Watched",
                                               options: [], icon: UNNotificationActionIcon(systemImageName: "checkmark.circle"))
        let mute = UNNotificationAction(identifier: Self.actionMute, title: "Mute This Show",
                                        options: [.destructive], icon: UNNotificationActionIcon(systemImageName: "bell.slash"))
        let category = UNNotificationCategory(identifier: Self.categoryEpisode, actions: [markWatched, mute],
                                              intentIdentifiers: [], options: [.customDismissAction])
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    func updateAuthorization() async {
        authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        let granted = (try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        await updateAuthorization()
        return granted
    }

    // MARK: Refresh

    /// Debounced refresh used after edits.
    func scheduleRefreshSoon() {
        pendingRefresh?.cancel()
        pendingRefresh = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            await refresh(reason: "edit")
        }
    }

    func refresh(reason: String) async {
        let prefs = NotificationPreferences.shared
        await updateAuthorization()
        guard let api = AppModel.shared.api else { return }
        guard prefs.enabled else {
            await removeAll()
            return
        }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "ytNoNotifPrompt") { return }
        #endif
        if authorization == .notDetermined {
            _ = await requestAuthorization()
        }
        guard authorization == .authorized || authorization == .provisional || authorization == .ephemeral else {
            return
        }
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            let now = Date()
            let start = Calendar.current.date(byAdding: .day, value: -1, to: now)!
            let end = Calendar.current.date(byAdding: .day, value: Self.lookaheadDays, to: now)!
            let response = try await api.calendar(from: start, to: end)
            let groups = buildGroups(response.events, now: now, prefs: prefs)
            try await apply(groups, prefs: prefs)
            lastRefresh = now
            lastError = nil
            UserDefaults.standard.set(now, forKey: "notif.lastRefresh")
        } catch is CancellationError {
        } catch {
            lastError = error.localizedDescription
        }
    }

    func removeAll() async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(Self.prefix) })
        scheduled = []
    }

    private func include(_ event: EventInfo, prefs: NotificationPreferences) -> Bool {
        guard let item = event.item, !event.dateUnknown else { return false }
        switch event.parentType {
        case .tv: guard prefs.notifyTV else { return false }
        case .anime: guard prefs.notifyAnime else { return false }
        case .movie: guard prefs.notifyMovies else { return false }
        default: return false
        }
        if let status = event.tracking?.status {
            if status == .planning && !prefs.includePlanning { return false }
            if status == .completed && !prefs.includeCompleted { return false }
            if status == .dropped || status == .paused { return false }
        }
        let key = NotificationPreferences.muteKey(source: item.source, type: item.mediaType, mediaId: item.mediaId)
        return !prefs.muted.contains(key)
    }

    func buildGroups(_ events: [EventInfo], now: Date, prefs: NotificationPreferences) -> [Group] {
        var groups: [String: Group] = [:]
        let calendar = Calendar.current
        for event in events where include(event, prefs: prefs) {
            guard let item = event.item else { continue }
            var fire: Date
            if event.timeUnknown {
                guard prefs.unknownTime == .morning else { continue }
                // Date-only releases: ping in the morning of the (UTC) release day.
                var utc = Calendar(identifier: .gregorian)
                utc.timeZone = TimeZone(identifier: "UTC")!
                let comps = utc.dateComponents([.year, .month, .day], from: event.datetime)
                fire = calendar.date(from: DateComponents(year: comps.year, month: comps.month, day: comps.day, hour: 9)) ?? event.datetime
            } else {
                fire = event.datetime.addingTimeInterval(TimeInterval(-prefs.leadMinutes * 60))
            }
            guard fire > now.addingTimeInterval(5) else { continue }
            // Episodes of the same show released at the same moment become one alert.
            let showKey = "\(item.source):\(item.mediaType.rawValue):\(item.mediaId):\(item.seasonNumber ?? -1)"
            let key = "\(showKey)@\(Int(fire.timeIntervalSince1970))"
            if groups[key] == nil {
                groups[key] = Group(key: key, fireDate: fire, airDate: event.datetime, timeKnown: !event.timeUnknown, events: [])
            }
            groups[key]?.events.append(event)
        }
        return groups.values
            .sorted { $0.fireDate < $1.fireDate }
            .prefix(Self.maxPending)
            .map { $0 }
    }

    private func apply(_ groups: [Group], prefs: NotificationPreferences) async throws {
        let center = UNUserNotificationCenter.current()
        let existing = await center.pendingNotificationRequests()
            .map(\.identifier).filter { $0.hasPrefix(Self.prefix) }
        center.removePendingNotificationRequests(withIdentifiers: existing)

        var summaries: [ScheduledAlert] = []
        for (index, group) in groups.enumerated() {
            let content = makeContent(for: group, prefs: prefs)
            if prefs.attachPosters, index < 30, let image = group.events.first?.item?.image,
               let attachment = await PosterAttachment.make(from: image) {
                content.attachments = [attachment]
            }
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: group.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            let id = Self.prefix + group.key.replacingOccurrences(of: " ", with: "_")
            try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            summaries.append(ScheduledAlert(id: id, title: content.title, subtitle: content.body,
                                            fireDate: group.fireDate, timeKnown: group.timeKnown,
                                            image: group.events.first?.item?.image))
        }
        scheduled = summaries
    }

    private func makeContent(for group: Group, prefs: NotificationPreferences) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        let first = group.events[0]
        let item = first.item!
        let numbers = group.events.compactMap(\.contentNumber).sorted()
        content.title = item.title
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.threadIdentifier = "\(item.source)-\(item.mediaId)"
        content.categoryIdentifier = Self.categoryEpisode
        content.relevanceScore = 0.8

        let isNow = prefs.leadMinutes == 0 || !group.timeKnown
        let verb: String
        if !group.timeKnown {
            verb = "airs today"
        } else if isNow {
            verb = numbers.count > 1 ? "are out now" : "is out now"
        } else {
            verb = "airs in \(prefs.leadMinutes) min"
        }

        switch first.parentType {
        case .tv:
            let season = item.seasonNumber ?? 0
            if numbers.count > 1, let lo = numbers.first, let hi = numbers.last {
                content.body = "Season \(season), episodes \(lo)–\(hi) \(verb)"
            } else if let n = numbers.first {
                content.body = "S\(season) · E\(n) \(verb)"
            } else {
                content.body = "Season \(season) \(verb.replacingOccurrences(of: "is out", with: "premieres"))"
            }
            content.subtitle = "New episode"
        case .anime:
            if numbers.count > 1, let lo = numbers.first, let hi = numbers.last {
                content.body = "Episodes \(lo)–\(hi) \(verb)"
            } else if let n = numbers.first {
                content.body = "Episode \(n) \(verb)"
            } else {
                content.body = "New episode \(verb)"
            }
            content.subtitle = "New anime episode"
        case .movie:
            content.body = group.timeKnown ? "Releases now" : "Releases today"
            content.subtitle = "Movie release"
        default:
            content.body = "New release"
        }

        var info: [String: Any] = [
            "source": item.source,
            "media_type": first.parentType.rawValue,
            "media_id": item.mediaId,
            "title": item.title,
        ]
        if let s = item.seasonNumber { info["season_number"] = s }
        if let n = numbers.last { info["episode_number"] = n }
        info["episode_count"] = numbers.count
        if let t = first.tracking { info["tracking_id"] = t.id }
        content.userInfo = info
        return content
    }

    // MARK: Actions

    /// "Mark as Watched" straight from the notification.
    func handleMarkWatched(userInfo: [AnyHashable: Any]) async {
        guard let api = AppModel.shared.api,
              let source = userInfo["source"] as? String,
              let mediaId = userInfo["media_id"] as? String,
              let typeRaw = userInfo["media_type"] as? String,
              let type = MediaType(rawValue: typeRaw),
              let episode = userInfo["episode_number"] as? Int else { return }
        do {
            switch type {
            case .tv:
                guard let season = userInfo["season_number"] as? Int else { return }
                _ = try await api.watchEpisode(source: source, mediaId: mediaId, season: season, episode: episode, upTo: true)
            case .anime:
                var changes = APIClient.TrackChanges()
                changes.progress = episode
                changes.status = .inProgress
                _ = try await api.save(type: .anime, source: source, mediaId: mediaId,
                                       instanceId: userInfo["tracking_id"] as? Int, changes: changes)
            default:
                return
            }
            AppModel.shared.didMutate()
        } catch {
            let content = UNMutableNotificationContent()
            content.title = "Couldn't mark as watched"
            content.body = error.localizedDescription
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    func handleMute(userInfo: [AnyHashable: Any]) async {
        guard let source = userInfo["source"] as? String,
              let mediaId = userInfo["media_id"] as? String,
              let typeRaw = userInfo["media_type"] as? String,
              let type = MediaType(rawValue: typeRaw) else { return }
        NotificationPreferences.shared.toggleMute(MediaRef(source: source, mediaType: type, mediaId: mediaId),
                                                  title: userInfo["title"] as? String)
        await refresh(reason: "mute")
    }

    func sendTest() async {
        let content = UNMutableNotificationContent()
        content.title = "Yamtrack"
        content.subtitle = "Test notification"
        content.body = "Alerts are working. You'll be notified the moment new episodes air."
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 3, repeats: false)
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "yt-test-\(UUID().uuidString)", content: content, trigger: trigger))
    }

    // MARK: Background refresh

    nonisolated static func scheduleBackgroundRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 2 * 60 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

/// Downloads a poster once and hands iOS a fresh copy for each notification
/// (the system moves attachment files into its own store).
enum PosterAttachment {
    private static let cacheDir: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("notification-posters", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func make(from urlString: String) async -> UNNotificationAttachment? {
        guard let url = URL.poster(urlString) else { return nil }
        let name = String(urlString.hashValue.magnitude)
        let cached = cacheDir.appendingPathComponent(name + ".jpg")
        if !FileManager.default.fileExists(atPath: cached.path) {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data),
                  let jpeg = image.jpegData(compressionQuality: 0.85) else { return nil }
            try? jpeg.write(to: cached)
        }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        guard (try? FileManager.default.copyItem(at: cached, to: copy)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: name, url: copy,
                                             options: [UNNotificationAttachmentOptionsTypeHintKey: "public.jpeg"])
    }
}
