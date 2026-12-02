import Foundation

/// Typed wrappers around every API endpoint.
extension APIClient {
    // MARK: Auth & meta

    func ping() async throws -> PingResponse { try await get("ping") }

    func login(username: String, password: String) async throws -> LoginResponse {
        try await post("auth/login", body: ["username": username, "password": password])
    }

    func login(userToken: String) async throws -> LoginResponse {
        try await post("auth/login", body: ["token": userToken])
    }

    func me() async throws -> UserInfo { try await get("me") }

    // MARK: Browse

    func home(sort: HomeSort) -> AsyncThrowingStream<HomeResponse, Error> {
        cachedGet("home", query: ["sort": sort.rawValue])
    }

    func library(type: MediaType, status: StatusFilter, sort: LibrarySort, search: String?, page: Int) async throws -> LibraryPage {
        try await get("library/\(type.rawValue)", query: [
            "status": status.rawValue,
            "sort": sort.rawValue,
            "search": (search?.isEmpty ?? true) ? nil : search,
            "page": String(page),
        ])
    }

    func libraryCounts() async throws -> LibraryCounts { try await get("library/counts") }

    func search(type: MediaType, query: String, source: String?, page: Int) async throws -> SearchResponse {
        try await get("search", query: ["media_type": type.rawValue, "q": query, "source": source, "page": String(page)])
    }

    func sources() async throws -> [String: SourceInfo] { try await get("sources") }

    func detail(_ ref: MediaRef) async throws -> MediaDetail {
        try await get("media/\(ref.source)/\(ref.mediaType.rawValue)/\(ref.mediaId.urlPathEscaped)")
    }

    func season(source: String, mediaId: String, number: Int) async throws -> SeasonDetail {
        try await get("media/\(source)/tv/\(mediaId.urlPathEscaped)/season/\(number)")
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

    func save(type: MediaType, source: String, mediaId: String, seasonNumber: Int? = nil,
              instanceId: Int? = nil, changes: TrackChanges) async throws -> TrackResponse {
        var body: [String: Any?] = [
            "media_type": type.rawValue,
            "source": source,
            "media_id": mediaId,
            "season_number": seasonNumber,
            "instance_id": instanceId,
        ]
        if let s = changes.status { body["status"] = s.rawValue }
        if let score = changes.score { body["score"] = score.map { $0 as Any } ?? NSNull() }
        if let p = changes.progress { body["progress"] = p }
        if let d = changes.startDate { body["start_date"] = d.map { DateParsing.isoString($0) as Any } ?? NSNull() }
        if let d = changes.endDate { body["end_date"] = d.map { DateParsing.isoString($0) as Any } ?? NSNull() }
        if let n = changes.notes { body["notes"] = n }
        if changes.newEntry { body["new_entry"] = true }
        return try await post("track/save", body: body)
    }

    func deleteEntry(type: MediaType, instanceId: Int) async throws -> OKResponse {
        try await post("track/delete", body: ["media_type": type.rawValue, "instance_id": instanceId])
    }

    func changeProgress(type: MediaType, instanceId: Int, increase: Bool) async throws -> TrackResponse {
        try await post("track/progress", body: [
            "media_type": type.rawValue, "instance_id": instanceId,
            "operation": increase ? "increase" : "decrease",
        ])
    }

    func sync(_ ref: MediaRef) async throws -> OKResponse {
        try await post("track/sync", body: [
            "media_type": ref.seasonNumber != nil ? MediaType.season.rawValue : ref.mediaType.rawValue,
            "source": ref.source, "media_id": ref.mediaId, "season_number": ref.seasonNumber,
        ])
    }

    func watchEpisode(source: String, mediaId: String, season: Int, episode: Int,
                      date: Date? = nil, upTo: Bool = false) async throws -> TrackResponse {
        try await post("episodes/watch", body: [
            "source": source, "media_id": mediaId, "season_number": season, "episode_number": episode,
            "end_date": date.map(DateParsing.isoString), "up_to": upTo ? true : nil,
        ])
    }

    func unwatchEpisode(source: String, mediaId: String, season: Int, episode: Int) async throws -> TrackResponse {
        try await post("episodes/unwatch", body: [
            "source": source, "media_id": mediaId, "season_number": season, "episode_number": episode,
        ])
    }

    func deleteWatch(episodeId: Int) async throws -> TrackResponse {
        try await post("episodes/delete_watch", body: ["episode_id": episodeId])
    }

    // MARK: History

    func history(_ ref: MediaRef, type: MediaType? = nil) async throws -> HistoryResponse {
        let t = type ?? (ref.seasonNumber != nil ? .season : ref.mediaType)
        return try await get("history/\(ref.source)/\(t.rawValue)/\(ref.mediaId.urlPathEscaped)",
                             query: ["season_number": ref.seasonNumber.map(String.init)])
    }

    func deleteHistory(type: MediaType, historyId: Int) async throws -> OKResponse {
        try await post("history/delete", body: ["media_type": type.rawValue, "history_id": historyId])
    }

    // MARK: Calendar

    func calendar(from start: Date, to end: Date) async throws -> CalendarResponse {
        try await get("calendar", query: ["start": DateParsing.dayString(start), "end": DateParsing.dayString(end)])
    }

    func reloadCalendar() async throws -> OKResponse { try await post("calendar/reload") }

    // MARK: Lists

    func lists() async throws -> ListsResponse { try await get("lists") }

    func createList(name: String, description: String) async throws -> ListResponse {
        try await post("lists", body: ["name": name, "description": description])
    }

    func updateList(id: Int, name: String, description: String) async throws -> ListResponse {
        try await post("lists/\(id)", body: ["name": name, "description": description])
    }

    func deleteList(id: Int) async throws -> OKResponse { try await delete("lists/\(id)") }

    func listDetail(id: Int, page: Int, sort: String, mediaType: MediaType?) async throws -> ListDetailPage {
        try await get("lists/\(id)", query: ["page": String(page), "sort": sort, "media_type": mediaType?.rawValue])
    }

    func lists(for ref: MediaRef) async throws -> ListsForItemResponse {
        let type: MediaType = ref.seasonNumber != nil ? .season : ref.mediaType
        return try await get("lists/for_item", query: [
            "media_type": type.rawValue, "source": ref.source, "media_id": ref.mediaId,
            "season_number": ref.seasonNumber.map(String.init),
        ])
    }

    func toggle(itemId: Int, listId: Int) async throws -> ToggleResponse {
        try await post("lists/toggle", body: ["item_id": itemId, "list_id": listId])
    }

    // MARK: Stats

    func statistics(start: Date?, end: Date?) async throws -> StatisticsResponse {
        try await get("statistics", query: [
            "start-date": start.map(DateParsing.dayString) ?? "all",
            "end-date": end.map(DateParsing.dayString) ?? "all",
        ])
    }
}

extension String {
    /// `appendingPathComponent` already percent-encodes; just guard against slashes.
    var urlPathEscaped: String { replacingOccurrences(of: "/", with: "%2F") }
}
