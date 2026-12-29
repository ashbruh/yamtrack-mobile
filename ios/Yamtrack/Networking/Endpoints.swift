import Foundation

/// The app's API surface, implemented on Yamtrack's official REST API
/// (`/api/v1/`). Screens that need several endpoints at once are put together
/// in OfficialComposites.swift. Responses are converted into the app's view
/// models here, so screens stay the same.
extension APIClient {
    // MARK: Paths

    static let v1 = "api/v1/"

    /// `api/v1/media/<type>/<source>/<id>/[<season>/[<episode>/]]`. Seasons and
    /// episodes live under their TV show.
    static func mediaPath(_ type: MediaType, _ source: String, _ mediaId: String,
                          season: Int? = nil, episode: Int? = nil) -> String {
        let routeType: MediaType = (type == .season || type == .episode) ? .tv : type
        var path = "\(v1)media/\(routeType.rawValue)/\(source)/\(mediaId.urlPathEscaped)/"
        if let season { path += "\(season)/" }
        if let season, let episode, season >= 0 { path += "\(episode)/" }
        return path
    }

    // MARK: Auth & meta

    /// The official API's version endpoint (needs no sign-in).
    func ping() async throws -> PingResponse {
        let info: OInfo = try await get("\(Self.v1)info/")
        return PingResponse(ok: true, service: "yamtrack", apiVersion: "v1", yamtrackVersion: info.version)
    }

    /// Signs in on Yamtrack's own sign-in page and uses the account's API token.
    func login(username: String, password: String) async throws -> LoginResponse {
        let token = try await fetchTokenWithPassword(username: username, password: password)
        self.token = token
        return LoginResponse(token: token, user: try await userInfo(username: username))
    }

    /// Sign in with the token shown in Yamtrack's settings (SSO accounts).
    func login(userToken: String) async throws -> LoginResponse {
        self.token = userToken
        // Any authenticated call validates the token.
        let _: OPage<OMedia> = try await get("\(Self.v1)media/", query: ["limit": "1"])
        return LoginResponse(token: userToken, user: try await userInfo(username: nil))
    }

    func me(username: String?) async throws -> UserInfo { try await userInfo(username: username) }

    private func userInfo(username: String?) async throws -> UserInfo {
        let info: OInfo = try await get("\(Self.v1)info/")
        let types: [MediaType] = [.tv, .movie, .anime, .manga, .game, .book, .comic, .boardgame]
        return UserInfo(id: 0, username: username ?? "Yamtrack user",
                        enabledMediaTypes: types.map(\.rawValue), activeMediaTypes: nil,
                        watchProviderRegion: nil, dateFormat: nil, calendarToken: token,
                        trackTime: info.trackTime, timezone: info.timezone,
                        apiVersion: "v1", yamtrackVersion: info.version, messages: nil)
    }

    // MARK: Browse

    func home(sort: HomeSort) -> AsyncThrowingStream<HomeResponse, Error> {
        let upstream: AsyncThrowingStream<UpNextData, Error> = cachedComposite("up_next|\(sort.rawValue)") {
            try await self.buildUpNext(sort: sort)
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await page in upstream {
                        continuation.yield(Self.homeResponse(page, sort: sort))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func homeResponse(_ page: UpNextData, sort: HomeSort) -> HomeResponse {
        let sections = page.sections.compactMap { section -> HomeSection? in
            guard let status = TrackStatus(rawValue: section.status) else { return nil }
            var order: [MediaType] = []
            var grouped: [MediaType: [MediaEntry]] = [:]
            for media in section.results {
                let entry = Convert.entry(media)
                if grouped[entry.mediaType] == nil { order.append(entry.mediaType) }
                grouped[entry.mediaType, default: []].append(entry)
            }
            return HomeSection(status: status, groups: order.map {
                HomeGroup(mediaType: $0, total: grouped[$0]!.count, items: grouped[$0]!)
            })
        }
        return HomeResponse(sort: sort.rawValue, sections: sections, messages: nil)
    }

    private static let libraryPageSize = 40

    func library(type: MediaType, status: StatusFilter, sort: LibrarySort, search: String?, page: Int) async throws -> LibraryPage {
        let sortValue: String = switch sort {
        case .title: "title_asc"
        case .score: "score_desc"
        case .progress: "progress_desc"
        case .startDate: "start_date_asc"
        case .endDate: "end_date_desc"
        }
        let result: OPage<OMedia> = try await get("\(Self.v1)media/\(type.rawValue)/", query: [
            "status": status.status.map { String($0.code) },
            "sort": sortValue,
            "search": (search?.isEmpty ?? true) ? nil : search,
            "limit": String(Self.libraryPageSize),
            "offset": String((page - 1) * Self.libraryPageSize),
        ])
        let total = result.pagination.total
        return LibraryPage(mediaType: type, page: page,
                           totalPages: max(1, Int((Double(total) / Double(Self.libraryPageSize)).rounded(.up))),
                           total: total, hasNext: result.pagination.next != nil,
                           results: result.results.map { Convert.entry($0, type: type) })
    }

    /// Entries per status for one media type (one cheap request per status).
    func libraryCounts(for type: MediaType) async throws -> [String: Int] {
        try await withThrowingTaskGroup(of: (String, Int).self) { group in
            for filter in StatusFilter.allCases {
                group.addTask {
                    let page: OPage<OMedia> = try await self.get("\(Self.v1)media/\(type.rawValue)/", query: [
                        "status": filter.status.map { String($0.code) }, "limit": "1",
                    ])
                    return (filter.rawValue, page.pagination.total)
                }
            }
            var counts: [String: Int] = [:]
            for try await (key, value) in group { counts[key] = value }
            return counts
        }
    }

    private static let searchPageSize = 20

    func search(type: MediaType, query: String, source: String?, page: Int) async throws -> SearchResponse {
        let result: OPage<ORelated> = try await get("\(Self.v1)search/\(type.rawValue)/", query: [
            "search": query, "source": source,
            "limit": String(Self.searchPageSize), "offset": String((page - 1) * Self.searchPageSize),
        ])
        let total = result.pagination.total
        return SearchResponse(mediaType: type, source: source, page: page,
                              totalPages: max(1, Int((Double(total) / Double(Self.searchPageSize)).rounded(.up))),
                              totalResults: total,
                              results: result.results.map(Convert.card))
    }

    /// Providers per media type (mirrors Yamtrack's app/config.py).
    func sources() async throws -> [String: SourceInfo] {
        func info(_ d: String, _ s: [(String, String)]) -> SourceInfo {
            SourceInfo(default: d, sources: s.map { SourceOption(value: $0.0, label: $0.1) })
        }
        let tmdb = ("tmdb", "The Movie Database"), mal = ("mal", "MyAnimeList"), anilist = ("anilist", "AniList")
        return [
            "tv": info("tmdb", [tmdb]),
            "movie": info("tmdb", [tmdb]),
            "anime": info("mal", [mal, anilist]),
            "manga": info("mal", [mal, anilist, ("mangaupdates", "MangaUpdates")]),
            "game": info("igdb", [("igdb", "Internet Game Database")]),
            "book": info("hardcover", [("hardcover", "Hardcover"), ("openlibrary", "Open Library")]),
            "comic": info("comicvine", [("comicvine", "Comic Vine")]),
            "boardgame": info("bgg", [("bgg", "BoardGameGeek")]),
        ]
    }

    func detail(_ ref: MediaRef) async throws -> MediaDetail {
        let path = Self.mediaPath(ref.mediaType, ref.source, ref.mediaId)
        async let completeTask: OComplete = get(path)
        async let recommendationsTask: [ORelated]? = try? get("\(path)recommendations/")
        async let upcomingTask: [EventInfo]? = try? upcoming(source: ref.source, mediaId: ref.mediaId)
        let complete = try await completeTask
        let recommendations = await recommendationsTask ?? []
        let upcoming = await upcomingTask ?? []

        let item = ItemRef(id: complete.id ?? 0, mediaId: complete.mediaId, source: complete.source,
                           mediaType: complete.mediaType, title: complete.title, image: complete.image,
                           seasonNumber: nil, episodeNumber: nil)
        var related: [String: [MediaCard]] = [:]
        var seasons: [SeasonSummary] = []
        for (key, entries) in complete.related ?? [:] {
            let cards = entries.compactMap { Convert.card($0, parent: complete) }
            if !cards.isEmpty { related[key] = cards }
            if key == "seasons" {
                seasons = entries.compactMap { e -> SeasonSummary? in
                    guard let number = e.item?.seasonNumber ?? e.seasonNumber,
                          let status = TrackStatus(code: e.status), let cid = e.consumptionId else { return nil }
                    return SeasonSummary(id: cid, seasonNumber: number, status: status, score: e.score,
                                         progress: e.progress ?? 0, image: e.item?.image ?? e.image)
                }
            }
        }
        if !recommendations.isEmpty { related["recommendations"] = recommendations.map(Convert.card) }

        let entries = complete.consumptions.map {
            Convert.entry($0, item: item, type: complete.mediaType, maxProgress: complete.maxProgress,
                          seasons: complete.mediaType == .tv ? seasons : nil,
                          repeats: complete.consumptions.count)
        }
        return MediaDetail(mediaId: complete.mediaId, source: complete.source, sourceUrl: complete.sourceUrl,
                           mediaType: complete.mediaType, title: complete.title,
                           maxProgress: complete.maxProgress, image: complete.image, synopsis: complete.synopsis,
                           genres: complete.genres, score: complete.score, scoreCount: complete.scoreCount,
                           details: complete.details, cast: nil, related: related, externalLinks: nil,
                           watchProviders: nil, entries: entries, upcoming: upcoming, itemId: complete.id)
    }

    func season(source: String, mediaId: String, number: Int) async throws -> SeasonDetail {
        async let extTask = buildSeason(source: source, mediaId: mediaId, number: number)
        async let completeTask: OComplete? = try? get(Self.mediaPath(.season, source, mediaId, season: number))
        let ext = try await extTask
        let complete = await completeTask

        let seasonItem = ItemRef(id: complete?.id ?? 0, mediaId: mediaId, source: source, mediaType: .season,
                                 title: ext.title ?? "", image: ext.image, seasonNumber: number, episodeNumber: nil)
        let episodes = ext.episodes.map { Convert.episode($0, season: number, show: ext) }
        let entries = (complete?.consumptions ?? []).map {
            Convert.entry($0, item: seasonItem, type: .season, maxProgress: episodes.count, seasons: nil,
                          repeats: nil, progressOverride: episodes.filter(\.isWatched).map(\.episodeNumber).max() ?? 0)
        }
        return SeasonDetail(mediaId: mediaId, source: source, title: ext.title,
                            seasonTitle: ext.seasonTitle ?? complete?.title, seasonNumber: number,
                            image: ext.image, synopsis: complete?.synopsis, score: complete?.score,
                            scoreCount: complete?.scoreCount, maxProgress: episodes.count,
                            details: complete?.details, tvTitle: ext.title, tvImage: ext.showImage,
                            seasonCount: ext.seasonCount, watchProviders: nil, episodes: episodes, entries: entries)
    }

    // MARK: Tracking

    struct TrackChanges {
        var status: TrackStatus?
        var score: Double??
        var progress: Int?
        var startDate: Date??
        var endDate: Date??
        var notes: String?
        var newEntry = false
    }

    private static func body(_ changes: TrackChanges) -> [String: Any?] {
        var body: [String: Any?] = [:]
        if let s = changes.status { body["status"] = s.code }
        if let score = changes.score { body["score"] = score.map { $0 as Any } ?? NSNull() }
        if let p = changes.progress { body["progress"] = p }
        if let d = changes.startDate { body["start_date"] = d.map { DateParsing.isoString($0) as Any } ?? NSNull() }
        if let d = changes.endDate { body["end_date"] = d.map { DateParsing.isoString($0) as Any } ?? NSNull() }
        if let n = changes.notes { body["notes"] = n }
        return body
    }

    /// Edits the entry `instanceId` (a consumption), or the latest entry, or
    /// starts tracking the media if the user doesn't track it yet.
    func save(type: MediaType, source: String, mediaId: String, seasonNumber: Int? = nil,
              instanceId: Int? = nil, changes: TrackChanges) async throws -> TrackResponse {
        let path = Self.mediaPath(type, source, mediaId, season: type == .season ? seasonNumber : nil)
        let fields = Self.body(changes)

        if !changes.newEntry {
            do {
                if let instanceId {
                    try await perform("PATCH", "\(path)history/\(instanceId)/", body: fields)
                } else if !fields.isEmpty {
                    try await perform("PATCH", path, body: fields)
                }
                return TrackResponse(entry: nil, created: false, messages: nil)
            } catch APIError.server(status: 404, _) {
                // Not tracked yet: fall through to create it.
            }
        }
        var create = fields
        create["source"] = source
        create["media_id"] = mediaId
        if type == .season { create["season_number"] = seasonNumber }
        if create["status"] == nil { create["status"] = (type == .movie ? TrackStatus.completed : .planning).code }
        // New media are checked with Yamtrack's web forms, where progress is
        // required for anime, manga, books, comics and board games.
        if type.hasProgressField && create["progress"] == nil { create["progress"] = 0 }
        try await perform("POST", "\(Self.v1)media/\(type.rawValue)/", body: create)
        return TrackResponse(entry: nil, created: true, messages: nil)
    }

    func deleteEntry(type: MediaType, source: String, mediaId: String, seasonNumber: Int? = nil,
                     instanceId: Int) async throws -> OKResponse {
        let path = Self.mediaPath(type, source, mediaId, season: type == .season ? seasonNumber : nil)
        try await perform("DELETE", "\(path)history/\(instanceId)/")
        return OKResponse(ok: true, message: nil, messages: nil)
    }

    /// One step forward/back: the next episode for seasons, ±1 (or ±30 min for games) otherwise.
    func changeProgress(entry: MediaEntry, increase: Bool) async throws -> TrackResponse {
        let item = entry.item
        if entry.mediaType == .season, let season = item.seasonNumber {
            if increase {
                _ = try await watchEpisode(source: item.source, mediaId: item.mediaId, season: season,
                                           episode: entry.progress + 1)
            } else if entry.progress > 0 {
                _ = try await unwatchEpisode(source: item.source, mediaId: item.mediaId, season: season,
                                             episode: entry.progress)
            }
        } else {
            let step = entry.mediaType == .game ? 30 : 1
            let progress = max(0, entry.progress + (increase ? step : -step))
            let path = Self.mediaPath(entry.mediaType, item.source, item.mediaId)
            try await perform("PATCH", "\(path)history/\(entry.id)/", body: ["progress": progress])
        }
        let delta = entry.mediaType == .game ? 30 : 1
        return TrackResponse(entry: entry.with(progress: max(0, entry.progress + (increase ? delta : -delta))),
                             created: false, messages: nil)
    }

    func sync(_ ref: MediaRef) async throws -> OKResponse {
        let type: MediaType = ref.seasonNumber != nil ? .season : ref.mediaType
        try await perform("POST", "\(Self.mediaPath(type, ref.source, ref.mediaId, season: ref.seasonNumber))sync/")
        return OKResponse(ok: true, message: nil, messages: nil)
    }

    func watchEpisode(source: String, mediaId: String, season: Int, episode: Int,
                      date: Date? = nil, upTo: Bool = false) async throws -> TrackResponse {
        var numbers = [episode]
        if upTo {
            let ext = try await buildSeason(source: source, mediaId: mediaId, number: season)
            let today = Calendar.current.startOfDay(for: .now)
            numbers = ext.episodes.filter { ep in
                guard ep.episodeNumber <= episode, !ep.watched else { return false }
                if ep.episodeNumber == episode { return true }
                if let aired = ep.airDatetime { return aired <= .now }
                return ep.airDate.flatMap(DateParsing.day).map { $0 <= today } ?? false
            }.map(\.episodeNumber)
            if numbers.isEmpty { numbers = [episode] }
        }
        let when = DateParsing.isoString(date ?? .now)
        for number in numbers.sorted() {
            try await perform("POST", "\(Self.v1)media/episode/", body: [
                "source": source, "media_id": mediaId, "season_number": season,
                "episode_number": number, "end_date": when,
            ])
        }
        return TrackResponse(entry: nil, created: true, messages: nil)
    }

    /// Removes the most recent watch of an episode.
    func unwatchEpisode(source: String, mediaId: String, season: Int, episode: Int) async throws -> TrackResponse {
        let watches = (try? await episodeWatches(source: source, mediaId: mediaId, season: season, episode: episode)) ?? []
        guard let latest = watches.first else {
            return TrackResponse(entry: nil, created: false, messages: nil)
        }
        return try await deleteWatch(source: source, mediaId: mediaId, season: season, episode: episode,
                                     watchId: latest.consumptionId)
    }

    func deleteWatch(source: String, mediaId: String, season: Int, episode: Int, watchId: Int) async throws -> TrackResponse {
        let path = Self.mediaPath(.episode, source, mediaId, season: season, episode: episode)
        try await perform("DELETE", "\(path)history/\(watchId)/")
        return TrackResponse(entry: nil, created: false, messages: nil)
    }

    // MARK: History

    func history(_ ref: MediaRef, type: MediaType? = nil) async throws -> HistoryResponse {
        let t = type ?? (ref.seasonNumber != nil ? .season : ref.mediaType)
        let path = Self.mediaPath(t, ref.source, ref.mediaId, season: t == .season ? ref.seasonNumber : nil)
        let page: OPage<OChangeEntry> = try await get("\(path)changes_history/", query: ["limit": "200"])
        let entries = page.results.map { entry in
            HistoryEntry(id: entry.id, date: entry.timestamp, entryNumber: nil,
                         changes: entry.changes.compactMap { Convert.describe($0, type: t) })
        }
        return HistoryResponse(totalEntries: 1, history: entries.filter { !$0.changes.isEmpty })
    }

    func deleteHistory(type: MediaType, historyId: Int) async throws -> OKResponse {
        try await perform("DELETE", "\(Self.v1)changes_history/\(type.rawValue)/\(historyId)/")
        return OKResponse(ok: true, message: nil, messages: nil)
    }

    // MARK: Calendar

    /// Releases in a date range, annotated with the user's in-progress/planning status.
    func calendar(from start: Date, to end: Date) async throws -> CalendarResponse {
        async let trackingTask = try? tracking()
        var events: [OEvent] = []
        var offset = 0
        while true {
            let page: OPage<OEvent> = try await get("\(Self.v1)calendar/", query: [
                "start_date": DateParsing.dayString(start), "end_date": DateParsing.dayString(end),
                "limit": "200", "offset": String(offset),
            ])
            events += page.results
            offset += page.results.count
            if page.pagination.next == nil || page.results.isEmpty || offset >= 2000 { break }
        }
        let tracking = await trackingTask ?? [:]
        try Task.checkCancellation()
        return CalendarResponse(events: events.map { Convert.event($0, tracking: tracking) }
            .sorted { $0.datetime < $1.datetime })
    }

    /// "source|media_id" -> (status, entry id) for in-progress and planned media.
    private func tracking() async throws -> [String: EventTracking] {
        var map: [String: EventTracking] = [:]
        for status in [TrackStatus.inProgress, .planning] {
            async let shows: [OMedia] = allPages("\(Self.v1)media/", query: ["status": String(status.code)])
            async let seasons: [OMedia] = allPages("\(Self.v1)media/season/", query: ["status": String(status.code)])
            for media in try await shows + seasons {
                let key = "\(media.item.source)|\(media.item.mediaId)"
                if map[key] == nil { map[key] = EventTracking(status: status, id: media.consumptionId ?? 0) }
            }
        }
        return map
    }

    private func upcoming(source: String, mediaId: String) async throws -> [EventInfo] {
        let now = Date()
        let end = Calendar.current.date(byAdding: .day, value: 120, to: now)!
        let start = Calendar.current.date(byAdding: .day, value: -1, to: now)!
        return try await calendar(from: start, to: end).events.filter {
            $0.item?.source == source && $0.item?.mediaId == mediaId
        }
    }

    func reloadCalendar() async throws -> OKResponse {
        try await perform("POST", "\(Self.v1)calendar/update/")
        return OKResponse(ok: true, message: nil, messages: nil)
    }

    // MARK: Lists

    func lists() async throws -> ListsResponse {
        let page: OPage<OList> = try await get("\(Self.v1)lists/", query: ["limit": "200"])
        return ListsResponse(lists: page.results.map { Convert.list($0, me: currentUsername) })
    }

    func createList(name: String, description: String) async throws -> ListResponse {
        let list: OList = try await post("\(Self.v1)lists/", body: ["name": name, "description": description])
        return ListResponse(list: Convert.list(list, me: currentUsername))
    }

    func updateList(id: Int, name: String, description: String) async throws -> ListResponse {
        let list: OList = try await patch("\(Self.v1)lists/\(id)/", body: ["name": name, "description": description])
        return ListResponse(list: Convert.list(list, me: currentUsername))
    }

    func deleteList(id: Int) async throws -> OKResponse {
        try await perform("DELETE", "\(Self.v1)lists/\(id)/")
        return OKResponse(ok: true, message: nil, messages: nil)
    }

    func listDetail(id: Int, page: Int, sort: String, mediaType: MediaType?) async throws -> ListDetailPage {
        async let infoTask: OList = get("\(Self.v1)lists/\(id)/", query: ["limit": "1"])
        let pageSize = 40
        let items: OPage<OMedia> = try await get("\(Self.v1)lists/\(id)/items/", query: [
            "limit": String(pageSize), "offset": String((page - 1) * pageSize),
        ])
        let info = try await infoTask
        var cards = items.results.map(Convert.card)
        if let mediaType { cards = cards.filter { $0.mediaType == mediaType || ($0.mediaType == .season && mediaType == .tv) } }
        switch sort {
        case "title": cards.sort { ($0.title ?? "").localizedCaseInsensitiveCompare($1.title ?? "") == .orderedAscending }
        case "media_type": cards.sort { $0.mediaType.rawValue < $1.mediaType.rawValue }
        default: break
        }
        let total = items.pagination.total
        return ListDetailPage(list: Convert.list(info, me: currentUsername), page: page,
                              totalPages: max(1, Int((Double(total) / Double(pageSize)).rounded(.up))),
                              total: total, hasNext: items.pagination.next != nil, results: cards)
    }

    func lists(for ref: MediaRef) async throws -> ListsForItemResponse {
        let type: MediaType = ref.seasonNumber != nil ? .season : ref.mediaType
        let path = Self.mediaPath(type, ref.source, ref.mediaId, season: ref.seasonNumber)
        async let allTask = lists()
        let member: OPage<OListMembership> = (try? await get("\(path)lists/", query: ["limit": "200"]))
            ?? OPage(pagination: .init(total: 0, limit: 0, offset: 0, next: nil), results: [])
        let memberIds = Set(member.results.map(\.listId))
        let all = try await allTask
        let item = ItemRef(id: 0, mediaId: ref.mediaId, source: ref.source, mediaType: type,
                           title: ref.title ?? "", image: ref.image, seasonNumber: ref.seasonNumber, episodeNumber: nil)
        return ListsForItemResponse(item: item, lists: all.lists.map {
            ListMembership(id: $0.id, name: $0.name, hasItem: memberIds.contains($0.id))
        })
    }

    func toggle(ref: MediaRef, listId: Int, add: Bool) async throws -> ToggleResponse {
        let type: MediaType = ref.seasonNumber != nil ? .season : ref.mediaType
        let path = Self.mediaPath(type, ref.source, ref.mediaId, season: ref.seasonNumber)
        try await perform(add ? "PUT" : "DELETE", "\(path)lists/\(listId)/")
        return ToggleResponse(listId: listId, itemId: 0, hasItem: add)
    }

    // MARK: Stats

    func statistics(start: Date?, end: Date?) async throws -> StatisticsResponse {
        let stats: OStats = try await get("\(Self.v1)statistics/", query: [
            "start_date": DateParsing.dayString(start ?? Date(timeIntervalSince1970: 0)),
            "end_date": DateParsing.dayString(end ?? .now),
        ])
        return Convert.stats(stats)
    }
}

extension MediaEntry {
    func with(progress: Int) -> MediaEntry {
        MediaEntry(id: id, mediaType: mediaType, item: item, status: status, score: score, progress: progress,
                   maxProgress: maxProgress, progressedAt: .now, startDate: startDate, endDate: endDate,
                   notes: notes, createdAt: createdAt, repeats: repeats, nextEvent: nextEvent,
                   lastWatched: lastWatched, seasons: seasons, episodes: episodes)
    }
}

extension String {
    /// `appendingPathComponent` already percent-encodes; just guard against slashes.
    var urlPathEscaped: String { replacingOccurrences(of: "/", with: "%2F") }
}

// MARK: - Conversions

enum Convert {
    /// Yamtrack stores date-only releases at 11:59:59.999 UTC.
    static func isTimeUnknown(_ date: Date) -> Bool {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let c = utc.dateComponents([.hour, .minute, .second], from: date)
        return c.hour == 11 && c.minute == 59 && c.second == 59
    }

    static func isDateUnknown(_ date: Date) -> Bool {
        Calendar(identifier: .gregorian).component(.year, from: date) >= 9999
    }

    static func item(_ i: OItem, id: Int?) -> ItemRef {
        ItemRef(id: id ?? 0, mediaId: i.mediaId, source: i.source, mediaType: i.mediaType, title: i.title,
                image: i.image, seasonNumber: i.seasonNumber, episodeNumber: i.episodeNumber)
    }

    static func entry(_ m: OMedia, type: MediaType? = nil) -> MediaEntry {
        let mediaType = m.mediaType ?? type ?? m.item.mediaType
        let next = m.nextEvent.map {
            EventInfo(id: 0, datetime: $0.datetime, contentNumber: $0.contentNumber,
                      timeUnknown: isTimeUnknown($0.datetime), dateUnknown: isDateUnknown($0.datetime),
                      title: m.item.title, item: nil, tracking: nil)
        }
        return MediaEntry(id: m.consumptionId ?? 0, mediaType: mediaType, item: item(m.item, id: m.id),
                          status: TrackStatus(code: m.status) ?? .planning, score: m.score,
                          progress: m.progress ?? 0, maxProgress: m.maxProgress, progressedAt: m.progressedAt,
                          startDate: m.startDate, endDate: m.endDate, notes: m.notes, createdAt: m.createdAt,
                          repeats: nil, nextEvent: next, lastWatched: nil, seasons: nil, episodes: nil)
    }

    static func entry(_ h: OHistory, item: ItemRef, type: MediaType, maxProgress: Int?,
                      seasons: [SeasonSummary]?, repeats: Int?, progressOverride: Int? = nil) -> MediaEntry {
        MediaEntry(id: h.consumptionId, mediaType: type, item: item,
                   status: TrackStatus(code: h.status) ?? .planning, score: h.score,
                   progress: progressOverride ?? h.progress ?? 0, maxProgress: maxProgress,
                   progressedAt: h.progressedAt, startDate: h.startDate, endDate: h.endDate, notes: h.notes,
                   createdAt: h.created, repeats: repeats, nextEvent: nil, lastWatched: nil,
                   seasons: seasons, episodes: nil)
    }

    static func card(_ r: ORelated) -> MediaCard {
        MediaCard(mediaId: r.mediaId, source: r.source, mediaType: r.mediaType, title: r.title, image: r.image)
    }

    static func card(_ m: OMedia) -> MediaCard {
        let status = TrackStatus(code: m.status)
        return MediaCard(mediaId: m.item.mediaId, source: m.item.source, mediaType: m.item.mediaType,
                         title: m.item.title, image: m.item.image, seasonNumber: m.item.seasonNumber,
                         tracked: (m.tracked ?? false) ? status.map {
                             TrackedSummary(id: m.consumptionId ?? 0, status: $0, score: m.score,
                                            progress: m.progress, maxProgress: nil)
                         } : nil,
                         itemId: m.id)
    }

    static func card(_ e: ORelatedEntry, parent: OComplete) -> MediaCard? {
        if let item = e.item {
            let status = TrackStatus(code: e.status)
            let isSeason = item.mediaType == .season
            return MediaCard(mediaId: item.mediaId, source: item.source, mediaType: item.mediaType,
                             title: isSeason ? parent.title : item.title, image: item.image,
                             seasonNumber: item.seasonNumber,
                             seasonTitle: isSeason ? item.title : nil,
                             tracked: (e.consumptionId != nil) ? status.map {
                                 TrackedSummary(id: e.consumptionId ?? 0, status: $0, score: e.score,
                                                progress: e.progress, maxProgress: nil)
                             } : nil)
        }
        guard let mediaId = e.mediaId, let source = e.source, let type = e.mediaType else { return nil }
        return MediaCard(mediaId: mediaId, source: source, mediaType: type, title: e.title, image: e.image,
                         seasonNumber: e.seasonNumber)
    }

    static func event(_ e: OEvent, tracking: [String: EventTracking]) -> EventInfo {
        // TV episodes come as "episode" items; the app models them as season items + content number.
        let isEpisode = e.item.mediaType == .episode
        let ref = ItemRef(id: 0, mediaId: e.item.mediaId, source: e.item.source,
                          mediaType: isEpisode ? .season : e.item.mediaType, title: e.item.title,
                          image: e.item.image, seasonNumber: e.item.seasonNumber, episodeNumber: nil)
        let number = e.contentNumber ?? e.item.episodeNumber
        var title = e.item.title
        if isEpisode, let s = e.item.seasonNumber { title += " S\(s)" }
        if let number { title += " E\(number)" }
        return EventInfo(id: e.id, datetime: e.datetime, contentNumber: number,
                         timeUnknown: isTimeUnknown(e.datetime), dateUnknown: isDateUnknown(e.datetime),
                         title: title, item: ref, tracking: tracking["\(e.item.source)|\(e.item.mediaId)"])
    }

    static func episode(_ e: SeasonData.Ep, season: Int, show: SeasonData) -> EpisodeInfo {
        let air = e.airDatetime.map {
            EventInfo(id: 0, datetime: $0, contentNumber: e.episodeNumber,
                      timeUnknown: !(e.airTimeKnown ?? false), dateUnknown: isDateUnknown($0),
                      title: "", item: nil, tracking: nil)
        }
        let runtime: String? = e.runtimeMinutes.map { m in m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m" }
        return EpisodeInfo(episodeNumber: e.episodeNumber, seasonNumber: season, title: e.title,
                           overview: e.overview, image: e.image, airDate: e.airDate, airDatetime: air,
                           runtime: runtime, runtimeMinutes: e.runtimeMinutes,
                           history: e.watches.map {
                               EpisodeWatch(id: $0.consumptionId, episodeNumber: e.episodeNumber,
                                            seasonNumber: season, endDate: $0.endDate, notes: $0.notes, createdAt: nil)
                           })
    }

    static func list(_ l: OList, me: String?) -> CustomListInfo {
        CustomListInfo(id: l.id, name: l.name, description: l.description, owner: l.owner?.username,
                       isOwner: me == nil || l.owner?.username == me,
                       collaborators: l.collaborators?.compactMap(\.username), itemCount: l.itemsCount,
                       images: l.image.flatMap { URL.poster($0) != nil ? [$0] : nil } ?? [],
                       updatedAt: l.latestUpdate)
    }

    static func describe(_ c: OChange, type: MediaType) -> HistoryChange? {
        let field = c.field.replacingOccurrences(of: "_", with: " ")
        func value(_ v: JSONValue?) -> String? {
            guard let v, v != .null else { return nil }
            if c.field == "status", let code = v.intValue { return TrackStatus(code: code)?.label(for: type) }
            if c.field.hasSuffix("date"), case .string(let s) = v, let d = DateParsing.parse(s) {
                return d.formatted(date: .abbreviated, time: .shortened)
            }
            return v.displayString
        }
        let new = value(c.newValue), old = value(c.oldValue)
        let text: String
        switch (old, new) {
        case (nil, nil): return nil
        case (nil, let n?):
            text = c.field == "notes" ? "Added notes" : "\(field.capitalized) set to \(n)"
        case (_?, nil):
            text = "\(field.capitalized) removed"
        case (let o?, let n?):
            text = c.field == "notes" ? "Notes changed" : "\(field.capitalized) changed from \(o) to \(n)"
        }
        return HistoryChange(field: c.field, description: text)
    }

    static func stats(_ s: OStats) -> StatisticsResponse {
        var totals: [String: Int] = [:]
        var byType: [String: [String: Int]] = [:]
        for dataset in s.statusDistribution.datasets {
            guard let status = dataset.label else { continue }
            totals[status] = dataset.total ?? Int(dataset.data.reduce(0, +))
            for (index, label) in s.statusDistribution.labels.enumerated() where index < dataset.data.count {
                byType[label, default: [:]][status] = Int(dataset.data[index])
            }
        }
        let scores = StatsScoreDistribution(
            labels: s.scoreDistribution.labels,
            datasets: s.scoreDistribution.datasets.map {
                StatsScoreDataset(label: $0.label ?? "", data: $0.data.map { Int($0) })
            },
            average: s.scoreDistribution.averageScore, totalScored: s.scoreDistribution.totalScored)
        let top: [StatsTopRated] = (s.topRated ?? []).compactMap { t in
            // item_id looks like "movie/tmdb/27205" or "tv/tmdb/1399/2"
            guard let parts = t.itemId?.split(separator: "/").map(String.init), parts.count >= 3,
                  let type = MediaType(rawValue: parts[0]) else { return nil }
            let season = parts.count > 3 ? Int(parts[3]) : nil
            let item = ItemRef(id: 0, mediaId: parts[2], source: parts[1],
                               mediaType: season != nil ? .season : type, title: t.title ?? "",
                               image: t.image, seasonNumber: season, episodeNumber: nil)
            return StatsTopRated(mediaType: item.mediaType, item: item, score: t.score)
        }
        return StatisticsResponse(mediaCount: s.mediaCount, statusTotals: totals, statusByType: byType,
                                  consumption: [], scoreDistribution: scores, topRated: top)
    }
}
