import Foundation

// Screens that need several official endpoints at once. These used to come
// from the ashbruh/Yamtrack extras (/api/ext/v1/); they are now put together
// on the device from Yamtrack's official REST API (/api/v1/), so the app works
// with the official Yamtrack image (API_ENABLED=True).

// MARK: - Models built on the device

/// Home ("Up Next"): in-progress and planned media with released episodes and
/// the next release, like Yamtrack's home page.
struct UpNextData: Codable {
    struct Section: Codable { let status: String; let results: [OMedia] }
    let sections: [Section]
}

/// A season with each episode's metadata, exact air time and the user's watches.
struct SeasonData: Codable {
    struct Watch: Codable {
        let consumptionId: Int
        let endDate: Date?
        let notes: String?
    }
    struct Ep: Codable {
        let episodeNumber: Int
        let title: String?
        let overview: String?
        let image: String?
        let airDate: String?
        let airDatetime: Date?
        let airTimeKnown: Bool?
        let runtimeMinutes: Int?
        let watched: Bool
        let watches: [Watch]
    }
    let mediaId: String
    let source: String
    let seasonNumber: Int
    let title: String?
    let seasonTitle: String?
    let image: String?
    let showImage: String?
    let seasonCount: Int?
    let episodes: [Ep]
}

/// `GET .../<season>/<episode>/`: provider metadata plus every watch.
struct OEpisodeComplete: Decodable {
    struct Details: Decodable {
        let airDate: String?
        let runtime: Int?
    }
    let title: String?
    let image: String?
    let synopsis: String?
    let details: Details?
    let consumptions: [OHistory]
}

extension OMedia {
    func with(mediaType: MediaType, maxProgress: Int?, nextEvent: ONextEvent?) -> OMedia {
        OMedia(id: id, consumptionId: consumptionId, item: item, tracked: tracked, createdAt: createdAt,
               score: score, status: status, progress: progress, progressedAt: progressedAt,
               startDate: startDate, endDate: endDate, notes: notes, mediaType: mediaType,
               maxProgress: maxProgress, nextEvent: nextEvent)
    }

    /// Yamtrack sorts ties by the last activity.
    var lastActivity: Date { progressedAt ?? createdAt ?? .distantPast }
}

/// Small time-limited disk cache for provider metadata that rarely changes
/// (total episodes, show posters), so Up Next doesn't refetch it every time.
actor MetadataCache {
    static let shared = MetadataCache()
    private struct Entry: Codable { let value: Data; let stored: Date }
    private let dir: URL

    init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("metadata-cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func file(_ key: String) -> URL {
        let safe = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key
        return dir.appendingPathComponent(String(safe.prefix(200)))
    }

    func value<T: Codable>(_ key: String, maxAge: TimeInterval) -> T? {
        guard let data = try? Data(contentsOf: file(key)),
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              Date().timeIntervalSince(entry.stored) < maxAge else { return nil }
        return try? JSONDecoder().decode(T.self, from: entry.value)
    }

    func store<T: Codable>(_ value: T, for key: String) {
        guard let encoded = try? JSONEncoder().encode(value),
              let data = try? JSONEncoder().encode(Entry(value: encoded, stored: Date())) else { return }
        try? data.write(to: file(key), options: .atomic)
    }

    func clear() {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
}

extension APIClient {
    // MARK: - Encoding the composites for the response cache

    static let compositeEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(DateParsing.isoString(date))
        }
        return e
    }()

    /// Yields the last copy saved under `key` (if any), then a fresh one from `build`.
    func cachedComposite<T: Codable>(_ key: String, build: @escaping @Sendable () async throws -> T) -> AsyncThrowingStream<T, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let cacheKey = "\(self.baseURL.absoluteString)#\(key)"
                if let cached = await ResponseCache.shared.data(for: cacheKey), let value: T = try? self.decode(cached) {
                    continuation.yield(value)
                }
                do {
                    let value = try await build()
                    if let data = try? Self.compositeEncoder.encode(value) {
                        await ResponseCache.shared.store(data, for: cacheKey)
                    }
                    continuation.yield(value)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Paging

    /// Every page of an official list endpoint (200 per request, the server's maximum).
    func allPages<T: Decodable>(_ path: String, query: [String: String?] = [:], cap: Int = 2000) async throws -> [T] {
        var results: [T] = []
        var offset = 0
        while true {
            var q = query
            q["limit"] = "200"
            q["offset"] = String(offset)
            let page: OPage<T> = try await get(path, query: q)
            results += page.results
            offset += page.results.count
            if page.pagination.next == nil || page.results.isEmpty || offset >= cap { break }
        }
        return results
    }

    // MARK: - Up Next

    /// What Yamtrack's home page shows: in-progress and planned media (seasons
    /// rather than whole shows), each with its released episodes and next release.
    func buildUpNext(sort: HomeSort) async throws -> UpNextData {
        let now = Date()
        async let futureTask = futureEvents(from: now)
        var sections: [UpNextData.Section] = []
        let statuses: [TrackStatus] = [.inProgress, .planning]
        var rows: [TrackStatus: [OMedia]] = [:]
        try await withThrowingTaskGroup(of: (TrackStatus, [OMedia]).self) { group in
            for status in statuses {
                group.addTask {
                    async let others: [OMedia] = self.allPages("\(Self.v1)media/", query: [
                        "status": String(status.code), "exclude": "tv,season,episode",
                    ])
                    async let seasons: [OMedia] = self.allPages("\(Self.v1)media/season/", query: [
                        "status": String(status.code),
                    ])
                    return (status, try await others + seasons)
                }
            }
            for try await (status, media) in group { rows[status] = media }
        }
        let future = (try? await futureTask) ?? [:]

        // Total episodes (or chapters) of the media that count them, fetched once per media.
        let counted = Set(statuses.flatMap { rows[$0] ?? [] }
            .filter { [.season, .anime, .manga, .comic].contains($0.item.mediaType) }
            .map { Self.eventKey($0) })
        let totals = await totals(for: counted, rows: statuses.flatMap { rows[$0] ?? [] })

        for status in statuses {
            let annotated = (rows[status] ?? []).map { media -> OMedia in
                let key = Self.eventKey(media)
                let upcoming = (future[key] ?? []).filter { !Convert.isDateUnknown($0.datetime) }
                let next = upcoming.min { $0.datetime < $1.datetime }
                let max: Int? = switch media.item.mediaType {
                case .movie: 1
                case .season, .anime, .manga, .comic:
                    // Released = all known minus the ones still to come (Yamtrack
                    // counts released events; future ones are what's left).
                    totals[key].map { total in
                        let unreleased = Set((future[key] ?? []).compactMap(\.contentNumber)).count
                        return Swift.max(0, total - unreleased)
                    }
                default: nil
                }
                return media.with(mediaType: media.item.mediaType, maxProgress: max,
                                  nextEvent: next.map { ONextEvent(datetime: $0.datetime, contentNumber: $0.contentNumber) })
            }
            sections.append(.init(status: status.rawValue, results: Self.sortHome(annotated, by: sort)))
        }
        return UpNextData(sections: sections)
    }

    /// "season|tmdb|1399|2", "anime|mal|52991|" ...: how events and media are matched.
    static func eventKey(_ media: OMedia) -> String {
        "\(media.item.mediaType.rawValue)|\(media.item.source)|\(media.item.mediaId)|\(media.item.seasonNumber.map(String.init) ?? "")"
    }

    static func eventKey(_ event: OEvent) -> String {
        "\(event.item.mediaType.rawValue)|\(event.item.source)|\(event.item.mediaId)|\(event.item.seasonNumber.map(String.init) ?? "")"
    }

    /// Releases from now on, keyed by media. (The calendar covers the user's media.)
    private func futureEvents(from now: Date) async throws -> [String: [OEvent]] {
        let end = Calendar.current.date(byAdding: .year, value: 3, to: now)!
        let events: [OEvent] = try await allPages("\(Self.v1)calendar/", query: [
            "start_date": DateParsing.dayString(now), "end_date": DateParsing.dayString(end),
        ], cap: 4000)
        var map: [String: [OEvent]] = [:]
        for event in events where event.datetime > now {
            map[Self.eventKey(event), default: []].append(event)
        }
        return map
    }

    /// The provider's total (episodes, chapters) per media, cached for 12 hours.
    private func totals(for keys: Set<String>, rows: [OMedia]) async -> [String: Int] {
        var byKey: [String: OMedia] = [:]
        for media in rows { byKey[Self.eventKey(media)] = media }
        var result: [String: Int] = [:]
        await withTaskGroup(of: (String, Int?).self) { group in
            var running = 0
            for key in keys {
                guard let media = byKey[key] else { continue }
                if running >= 6, let done = await group.next() {
                    if let total = done.1 { result[done.0] = total }
                    running -= 1
                }
                running += 1
                group.addTask {
                    let cacheKey = "\(self.baseURL.absoluteString)#total#\(key)"
                    if let cached: Int = await MetadataCache.shared.value(cacheKey, maxAge: 12 * 3600) {
                        return (key, cached)
                    }
                    let item = media.item
                    let path = Self.mediaPath(item.mediaType, item.source, item.mediaId,
                                              season: item.mediaType == .season ? item.seasonNumber : nil)
                    guard let complete: OComplete = try? await self.get(path), let total = complete.maxProgress else {
                        return (key, nil)
                    }
                    await MetadataCache.shared.store(total, for: cacheKey)
                    return (key, total)
                }
            }
            for await (k, v) in group { if let v { result[k] = v } }
        }
        return result
    }

    /// Yamtrack's home sort, with the same tie-breakers (last activity, then title).
    static func sortHome(_ list: [OMedia], by sort: HomeSort) -> [OMedia] {
        func ratio(_ m: OMedia) -> Double {
            guard let max = m.maxProgress, max > 0 else { return 0 }
            return Double(m.progress ?? 0) / Double(max) * 100
        }
        func primary(_ a: OMedia, _ b: OMedia) -> Bool? {
            switch sort {
            case .upcoming:
                switch (a.nextEvent, b.nextEvent) {
                case (nil, nil): return nil
                case (nil, _): return false
                case (_, nil): return true
                case let (x?, y?): return x.datetime == y.datetime ? nil : x.datetime < y.datetime
                }
            case .recent:
                return a.lastActivity == b.lastActivity ? nil : a.lastActivity > b.lastActivity
            case .completion:
                let an = a.maxProgress == nil, bn = b.maxProgress == nil
                if an != bn { return bn }
                let ra = ratio(a), rb = ratio(b)
                return ra == rb ? nil : ra > rb
            case .episodesLeft:
                let an = a.maxProgress == nil, bn = b.maxProgress == nil
                if an != bn { return bn }
                let la = (a.maxProgress ?? 0) - (a.progress ?? 0), lb = (b.maxProgress ?? 0) - (b.progress ?? 0)
                return la == lb ? nil : la < lb
            case .title:
                let ta = a.item.title.lowercased(), tb = b.item.title.lowercased()
                return ta == tb ? nil : ta < tb
            }
        }
        return list.sorted { a, b in
            if let first = primary(a, b) { return first }
            if a.lastActivity != b.lastActivity { return a.lastActivity > b.lastActivity }
            return a.item.title.lowercased() < b.item.title.lowercased()
        }
    }

    // MARK: - Season

    /// A season screen's data: the episode list, each episode's metadata and
    /// watches, and exact air times from Yamtrack's release calendar.
    func buildSeason(source: String, mediaId: String, number: Int) async throws -> SeasonData {
        let seasonPath = Self.mediaPath(.season, source, mediaId, season: number)
        async let listTask: [OMedia] = allPages("\(seasonPath)episodes/")
        async let seasonTask: OComplete? = try? get(seasonPath) as OComplete
        async let showTask = showSummary(source: source, mediaId: mediaId)

        let numbers = Array(Set(try await listTask.compactMap(\.item.episodeNumber))).sorted()
        let season = await seasonTask
        let show = await showTask

        // Each episode's metadata and every watch (up to 8 requests at a time).
        var details: [Int: OEpisodeComplete] = [:]
        try await withThrowingTaskGroup(of: (Int, OEpisodeComplete?).self) { group in
            var running = 0
            for n in numbers {
                if running >= 8, let done = try await group.next() {
                    details[done.0] = done.1
                    running -= 1
                }
                running += 1
                group.addTask {
                    let path = Self.mediaPath(.episode, source, mediaId, season: number, episode: n)
                    let detail: OEpisodeComplete? = try? await self.get(path)
                    return (n, detail)
                }
            }
            for try await (k, v) in group { details[k] = v }
        }

        // Exact air times: the season's release events around its air dates.
        let days: [Date] = details.values.compactMap { detail -> Date? in
            guard let day = detail.details?.airDate else { return nil }
            return DateParsing.day(day)
        }
        var airTimes: [Int: Date] = [:]
        if let first = days.min(), let last = days.max() {
            let start = Calendar.current.date(byAdding: .day, value: -2, to: first)!
            let end = Calendar.current.date(byAdding: .day, value: 2, to: last)!
            let events: [OEvent] = (try? await allPages("\(Self.v1)calendar/", query: [
                "start_date": DateParsing.dayString(start), "end_date": DateParsing.dayString(end),
            ], cap: 4000)) ?? []
            for event in events where event.item.mediaType == .season && event.item.source == source
                && event.item.mediaId == mediaId && event.item.seasonNumber == number {
                if let n = event.contentNumber, !Convert.isDateUnknown(event.datetime) { airTimes[n] = event.datetime }
            }
        }

        let episodes = numbers.map { n -> SeasonData.Ep in
            let d = details[n]
            let watches = (d?.consumptions ?? [])
                .sorted { ($0.endDate ?? .distantFuture) > ($1.endDate ?? .distantFuture) }
                .map { SeasonData.Watch(consumptionId: $0.consumptionId, endDate: $0.endDate, notes: $0.notes) }
            let air = airTimes[n]
            return SeasonData.Ep(episodeNumber: n, title: d?.title, overview: d?.synopsis, image: d?.image,
                                 airDate: d?.details?.airDate, airDatetime: air,
                                 airTimeKnown: air.map { !Convert.isTimeUnknown($0) } ?? false,
                                 runtimeMinutes: d?.details?.runtime, watched: !watches.isEmpty, watches: watches)
        }
        let seasonTitle = show?.seasonTitles[number] ?? "Season \(number)"
        return SeasonData(mediaId: mediaId, source: source, seasonNumber: number,
                          title: show?.title ?? season?.title, seasonTitle: seasonTitle,
                          image: season?.image, showImage: show?.image, seasonCount: show?.seasonCount,
                          episodes: episodes)
    }

    struct ShowSummary: Codable {
        let title: String
        let image: String?
        let seasonCount: Int?
        /// Named seasons ("Book One: Water"); missing when only "Season N".
        let seasonTitles: [Int: String]
    }

    /// The show's title, poster and number of seasons (cached for 12 hours).
    private func showSummary(source: String, mediaId: String) async -> ShowSummary? {
        let cacheKey = "\(baseURL.absoluteString)#show#\(source)|\(mediaId)"
        if let cached: ShowSummary = await MetadataCache.shared.value(cacheKey, maxAge: 12 * 3600) { return cached }
        guard let show: OComplete = try? await get(Self.mediaPath(.tv, source, mediaId)) else { return nil }
        var count: Int?
        if case .number(let n)? = show.details?["seasons"] { count = Int(n) }
        if count == nil { count = show.related?["seasons"]?.filter { ($0.item?.seasonNumber ?? $0.seasonNumber ?? 0) > 0 }.count }
        var titles: [Int: String] = [:]
        for entry in show.related?["seasons"] ?? [] {
            guard let n = entry.item?.seasonNumber ?? entry.seasonNumber,
                  let t = entry.item?.title ?? entry.title, !t.isEmpty, t != show.title else { continue }
            titles[n] = t
        }
        let summary = ShowSummary(title: show.title, image: show.image, seasonCount: count, seasonTitles: titles)
        await MetadataCache.shared.store(summary, for: cacheKey)
        return summary
    }

    /// Every watch of one episode, newest first.
    func episodeWatches(source: String, mediaId: String, season: Int, episode: Int) async throws -> [OHistory] {
        let path = Self.mediaPath(.episode, source, mediaId, season: season, episode: episode)
        let detail: OEpisodeComplete = try await get(path)
        return detail.consumptions.sorted { ($0.endDate ?? .distantFuture) > ($1.endDate ?? .distantFuture) }
    }

    // MARK: - Sign in with username and password

    /// Signs in through Yamtrack's own sign-in page and reads the API token from
    /// Settings > Integrations, the same token the official API uses. Nothing is
    /// stored but the token.
    func fetchTokenWithPassword(username: String, password: String) async throws -> String {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 45
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        let web = URLSession(configuration: config)
        defer { web.invalidateAndCancel() }

        let loginURL = baseURL.appendingPathComponent("accounts/login/")
        func request(_ url: URL) -> URLRequest {
            var r = URLRequest(url: url)
            r.setValue("text/html", forHTTPHeaderField: "Accept")
            for (k, v) in extraHeaders where !k.isEmpty { r.setValue(v, forHTTPHeaderField: k) }
            return r
        }

        // 1. The sign-in form and its CSRF token.
        let (formData, formResponse) = try await web.data(for: request(loginURL))
        let form = String(decoding: formData, as: UTF8.self)
        guard let csrf = Self.attribute("value", near: "name=\"csrfmiddlewaretoken\"", in: form) else {
            throw APIError.notAnAPI(Self.webBlocked(formResponse))
        }

        // 2. Post the credentials like the web page does.
        var post = request(loginURL)
        post.httpMethod = "POST"
        post.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        post.setValue(loginURL.absoluteString, forHTTPHeaderField: "Referer")
        if let scheme = baseURL.scheme, let host = baseURL.host {
            post.setValue("\(scheme)://\(host)\(baseURL.port.map { ":\($0)" } ?? "")", forHTTPHeaderField: "Origin")
        }
        post.httpBody = Self.formEncode(["csrfmiddlewaretoken": csrf, "login": username, "password": password])
        let (_, postResponse) = try await web.data(for: post)
        if let http = postResponse as? HTTPURLResponse {
            if http.statusCode == 429 {
                throw APIError.server(status: 429, message: "Too many sign-in attempts. Try again in a few minutes.")
            }
            if http.statusCode == 403 {
                throw APIError.server(status: 403, message: "Yamtrack refused the sign-in (CSRF check). Make sure the server's CSRF setting lists this address.")
            }
            if http.url?.path.hasSuffix("/accounts/login/") == true {
                throw APIError.unauthorized("Incorrect username or password.")
            }
        }

        // 3. The token, from the integrations settings page.
        let (pageData, pageResponse) = try await web.data(for: request(baseURL.appendingPathComponent("settings/integrations")))
        if let http = pageResponse as? HTTPURLResponse, http.url?.path.hasSuffix("/accounts/login/") == true {
            throw APIError.unauthorized("Incorrect username or password.")
        }
        let page = String(decoding: pageData, as: UTF8.self)
        guard let token = Self.attribute("value", near: "id=\"token\"", in: page), !token.isEmpty else {
            throw APIError.notAnAPI(Self.webBlocked(pageResponse))
        }
        return token
    }

    private static func webBlocked(_ response: URLResponse) -> String {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return "Couldn't open Yamtrack's sign-in page (HTTP \(status)). If an auth proxy such as Pangolin protects the server, add bypass rules for /accounts/login/ and /settings/integrations, or sign in with your API token instead."
    }

    /// The value of `name="..."` in the HTML tag that contains `marker`.
    static func attribute(_ name: String, near marker: String, in html: String) -> String? {
        guard let markerRange = html.range(of: marker) else { return nil }
        let tagStart = html[..<markerRange.lowerBound].lastIndex(of: "<") ?? markerRange.lowerBound
        guard let tagEnd = html[markerRange.upperBound...].firstIndex(of: ">") else { return nil }
        let tag = html[tagStart..<tagEnd]
        guard let attr = tag.range(of: "\(name)=\"") else { return nil }
        let rest = tag[attr.upperBound...]
        guard let close = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<close])
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    private static func formEncode(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = fields.map { key, value in
            "\(key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&")
        return Data(body.utf8)
    }
}
