import Foundation

// MARK: - Generic JSON

/// Loosely typed JSON used for provider "details" blocks whose keys vary.
enum JSONValue: Codable, Hashable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) }
        else { self = .null }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }

    /// Human readable rendering used in info grids.
    var displayString: String? {
        switch self {
        case .string(let s): return s.isEmpty ? nil : s
        case .number(let n):
            return n.rounded() == n ? String(Int(n)) : String(format: "%.1f", n)
        case .bool(let b): return b ? "Yes" : "No"
        case .array(let a):
            let parts = a.compactMap(\.displayString)
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        case .object(let o):
            if let name = o["name"]?.displayString { return name }
            return nil
        case .null: return nil
        }
    }

    var intValue: Int? {
        switch self {
        case .number(let n): return Int(n)
        case .string(let s): return Int(s)
        default: return nil
        }
    }
}

// MARK: - Core

struct ItemRef: Codable, Hashable, Identifiable {
    let id: Int
    let mediaId: String
    let source: String
    let mediaType: MediaType
    let title: String
    let image: String?
    let seasonNumber: Int?
    let episodeNumber: Int?

    var imageURL: URL? { URL.poster(image) }

    var displayTitle: String {
        if let s = seasonNumber, mediaType == .season { return "\(title) · Season \(s)" }
        return title
    }

    var ref: MediaRef {
        if mediaType == .season, let s = seasonNumber {
            return MediaRef(source: source, mediaType: .tv, mediaId: mediaId, title: title, image: image, seasonNumber: s)
        }
        return MediaRef(source: source, mediaType: mediaType, mediaId: mediaId, title: title, image: image)
    }
}

/// Lightweight pointer used for navigation before details are loaded.
struct MediaRef: Hashable, Codable {
    var source: String
    var mediaType: MediaType
    var mediaId: String
    var title: String?
    var image: String?
    var seasonNumber: Int? = nil
}

struct EventTracking: Codable, Hashable {
    let status: TrackStatus
    let id: Int
}

struct EventInfo: Codable, Hashable, Identifiable {
    let id: Int
    let datetime: Date
    let contentNumber: Int?
    let timeUnknown: Bool
    let dateUnknown: Bool
    let title: String
    let item: ItemRef?
    let tracking: EventTracking?

    /// "S2 · E5", "E12" or nil.
    var episodeLabel: String? {
        guard let n = contentNumber else { return nil }
        if let item, item.mediaType == .season, let s = item.seasonNumber {
            return "S\(s) · E\(n)"
        }
        if let item, item.mediaType == .anime { return "Episode \(n)" }
        if let item, item.mediaType == .movie { return nil }
        return "#\(n)"
    }

    var parentType: MediaType {
        guard let item else { return .tv }
        return item.mediaType == .season ? .tv : item.mediaType
    }
}

struct SeasonSummary: Codable, Hashable, Identifiable {
    let id: Int
    let seasonNumber: Int
    let status: TrackStatus
    let score: Double?
    let progress: Int
    let image: String?
}

struct EpisodeWatch: Codable, Hashable, Identifiable {
    let id: Int
    let episodeNumber: Int?
    let seasonNumber: Int?
    let endDate: Date?
    let notes: String?
    let createdAt: Date?
}

/// One tracking entry of the user (a movie watch, an anime, a TV show, a season...).
struct MediaEntry: Codable, Hashable, Identifiable {
    let id: Int
    let mediaType: MediaType
    let item: ItemRef
    let status: TrackStatus
    let score: Double?
    let progress: Int
    let maxProgress: Int?
    let progressedAt: Date?
    let startDate: Date?
    let endDate: Date?
    let notes: String?
    let createdAt: Date?
    let repeats: Int?
    let nextEvent: EventInfo?
    let lastWatched: String?
    let seasons: [SeasonSummary]?
    let episodes: [EpisodeWatch]?

    var fraction: Double? {
        guard let max = maxProgress, max > 0 else { return nil }
        return min(1, Double(progress) / Double(max))
    }

    var progressText: String {
        if mediaType == .movie { return status == .completed ? "Watched" : status.label(for: .movie) }
        if let max = maxProgress, max > 0 { return "\(progress) / \(max)" }
        return "\(progress)"
    }

    /// Unwatched episodes that have already aired.
    var behind: Int? {
        guard let max = maxProgress, max > 0 else { return nil }
        return Swift.max(0, max - progress)
    }
}

struct TrackedSummary: Codable, Hashable {
    let id: Int
    let status: TrackStatus
    let score: Double?
    let progress: Int?
    let maxProgress: Int?
}

/// A search result, related title, recommendation or list item.
struct MediaCard: Codable, Hashable, Identifiable {
    let mediaId: String
    let source: String
    let mediaType: MediaType
    let title: String?
    let image: String?
    let releaseYear: JSONValue?
    let year: JSONValue?
    let seasonNumber: Int?
    let seasonTitle: String?
    let firstAirDate: String?
    let maxProgress: Int?
    let tracked: TrackedSummary?
    /// Present for list items (database Item id).
    let itemId: Int?

    var id: String { "\(source)-\(mediaType.rawValue)-\(mediaId)-\(seasonNumber ?? -1)" }

    enum CodingKeys: String, CodingKey {
        case mediaId, source, mediaType, title, image, releaseYear, year, seasonNumber
        case seasonTitle, firstAirDate, maxProgress, tracked
        case itemId = "id"
    }

    init(mediaId: String, source: String, mediaType: MediaType, title: String?, image: String?,
         releaseYear: JSONValue? = nil, year: JSONValue? = nil, seasonNumber: Int? = nil,
         seasonTitle: String? = nil, firstAirDate: String? = nil, maxProgress: Int? = nil,
         tracked: TrackedSummary? = nil, itemId: Int? = nil) {
        self.mediaId = mediaId; self.source = source; self.mediaType = mediaType
        self.title = title; self.image = image; self.releaseYear = releaseYear; self.year = year
        self.seasonNumber = seasonNumber; self.seasonTitle = seasonTitle; self.firstAirDate = firstAirDate
        self.maxProgress = maxProgress; self.tracked = tracked; self.itemId = itemId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try? c.decode(String.self, forKey: .mediaId) { mediaId = s }
        else if let i = try? c.decode(Int.self, forKey: .mediaId) { mediaId = String(i) }
        else { mediaId = "" }
        source = try c.decode(String.self, forKey: .source)
        mediaType = try c.decode(MediaType.self, forKey: .mediaType)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        image = try? c.decodeIfPresent(String.self, forKey: .image)
        releaseYear = try? c.decodeIfPresent(JSONValue.self, forKey: .releaseYear)
        year = try? c.decodeIfPresent(JSONValue.self, forKey: .year)
        seasonNumber = try? c.decodeIfPresent(Int.self, forKey: .seasonNumber)
        seasonTitle = try? c.decodeIfPresent(String.self, forKey: .seasonTitle)
        firstAirDate = try? c.decodeIfPresent(String.self, forKey: .firstAirDate)
        maxProgress = try? c.decodeIfPresent(Int.self, forKey: .maxProgress)
        tracked = try? c.decodeIfPresent(TrackedSummary.self, forKey: .tracked)
        itemId = try? c.decodeIfPresent(Int.self, forKey: .itemId)
    }

    var yearText: String? { releaseYear?.displayString ?? year?.displayString }

    var ref: MediaRef {
        MediaRef(source: source, mediaType: mediaType == .season ? .tv : mediaType,
                 mediaId: mediaId, title: title, image: image,
                 seasonNumber: mediaType == .season ? seasonNumber : nil)
    }
}

struct CastMember: Codable, Hashable, Identifiable {
    let id: Int?
    let name: String?
    let character: String?
    let image: String?
    var stableId: String { "\(id ?? 0)-\(name ?? "")-\(character ?? "")" }
}

struct WatchProvider: Codable, Hashable, Identifiable {
    let providerId: Int?
    let providerName: String?
    let image: String?
    var id: Int { providerId ?? providerName.hashValue }
}

struct MediaDetail: Codable, Hashable {
    let mediaId: String
    let source: String
    let sourceUrl: String?
    let mediaType: MediaType
    let title: String
    let maxProgress: Int?
    let image: String?
    let synopsis: String?
    let genres: [String]?
    let score: Double?
    let scoreCount: Int?
    let details: [String: JSONValue]?
    let cast: [CastMember]?
    let related: [String: [MediaCard]]?
    let externalLinks: [String: String]?
    let watchProviders: [WatchProvider]?
    let entries: [MediaEntry]
    let upcoming: [EventInfo]?
    let itemId: Int?
}

struct EpisodeInfo: Codable, Hashable, Identifiable {
    let episodeNumber: Int
    let seasonNumber: Int?
    let title: String?
    let overview: String?
    let image: String?
    let airDate: String?
    let airDatetime: EventInfo?
    let runtime: String?
    let runtimeMinutes: Int?
    let history: [EpisodeWatch]

    var id: Int { episodeNumber }
    var isWatched: Bool { !history.isEmpty }

    /// Exact air moment when known, otherwise the air date.
    var airMoment: Date? {
        if let e = airDatetime, !e.dateUnknown { return e.datetime }
        return airDate.flatMap(DateParsing.day)
    }

    var hasAired: Bool {
        guard let m = airMoment else { return false }
        if let e = airDatetime, !e.timeUnknown { return m <= .now }
        return Calendar.current.startOfDay(for: m) <= .now
    }
}

struct SeasonDetail: Codable, Hashable {
    let mediaId: String?
    let source: String?
    let title: String?
    let seasonTitle: String?
    let seasonNumber: Int
    let image: String?
    let synopsis: String?
    let score: Double?
    let scoreCount: Int?
    let maxProgress: Int?
    let details: [String: JSONValue]?
    let tvTitle: String?
    let tvImage: String?
    let seasonCount: Int?
    let watchProviders: [WatchProvider]?
    let episodes: [EpisodeInfo]
    let entries: [MediaEntry]
}

// MARK: - Responses

struct ServerMessage: Codable, Hashable, Identifiable {
    let level: String
    let message: String
    var id: String { level + message }
}

struct UserInfo: Codable, Hashable {
    let id: Int
    let username: String
    let enabledMediaTypes: [String]
    let activeMediaTypes: [String]?
    let watchProviderRegion: String?
    let dateFormat: String?
    let calendarToken: String?
    let trackTime: Bool?
    let timezone: String?
    let apiVersion: String?
    let yamtrackVersion: String?
    let messages: [ServerMessage]?

    var enabledTypes: [MediaType] { enabledMediaTypes.compactMap(MediaType.init(rawValue:)) }
}

struct LoginResponse: Codable { let token: String; let user: UserInfo }

struct PingResponse: Codable {
    let ok: Bool
    let service: String?
    let apiVersion: String?
    let yamtrackVersion: String?
}

struct HomeGroup: Codable, Hashable, Identifiable {
    let mediaType: MediaType
    let total: Int
    let items: [MediaEntry]
    var id: String { mediaType.rawValue }
}

struct HomeSection: Codable, Hashable {
    let status: TrackStatus
    let groups: [HomeGroup]
}

struct HomeResponse: Codable, Hashable {
    let sort: String
    let sections: [HomeSection]
    let messages: [ServerMessage]?
}

struct LibraryPage: Codable, Hashable {
    let mediaType: MediaType
    let page: Int
    let totalPages: Int
    let total: Int
    let hasNext: Bool
    let results: [MediaEntry]
}

struct LibraryCounts: Codable { let counts: [String: [String: Int]] }

struct SearchResponse: Codable {
    let mediaType: MediaType?
    let source: String?
    let page: Int
    let totalPages: Int
    let totalResults: Int
    let results: [MediaCard]
}

struct SourceOption: Codable, Hashable { let value: String; let label: String }
struct SourceInfo: Codable, Hashable { let `default`: String; let sources: [SourceOption] }

struct TrackResponse: Codable {
    let entry: MediaEntry?
    let created: Bool?
    let messages: [ServerMessage]?
}

struct OKResponse: Codable {
    let ok: Bool?
    let message: String?
    let messages: [ServerMessage]?
}

struct CalendarResponse: Codable {
    let events: [EventInfo]
}

struct HistoryChange: Codable, Hashable {
    let field: String?
    let description: String?
}

struct HistoryEntry: Codable, Hashable, Identifiable {
    let id: Int
    let date: Date
    let entryNumber: Int?
    let changes: [HistoryChange]
}

struct HistoryResponse: Codable {
    let totalEntries: Int
    let history: [HistoryEntry]
}

struct CustomListInfo: Codable, Hashable, Identifiable {
    let id: Int
    let name: String
    let description: String?
    let owner: String?
    let isOwner: Bool?
    let collaborators: [String]?
    let itemCount: Int?
    let images: [String]?
    let updatedAt: Date?
}

struct ListsResponse: Codable { let lists: [CustomListInfo] }
struct ListResponse: Codable { let list: CustomListInfo }

struct ListDetailPage: Codable {
    let list: CustomListInfo
    let page: Int
    let totalPages: Int
    let total: Int
    let hasNext: Bool
    let results: [MediaCard]
}

struct ListMembership: Codable, Hashable, Identifiable {
    let id: Int
    let name: String
    var hasItem: Bool
}

struct ListsForItemResponse: Codable {
    let item: ItemRef
    let lists: [ListMembership]
}

struct ToggleResponse: Codable { let listId: Int; let itemId: Int; let hasItem: Bool }

struct StatsTopRated: Codable, Hashable {
    let mediaType: MediaType
    let item: ItemRef
    let score: Double?
}

struct StatsConsumption: Codable, Hashable {
    let mediaType: String
    let value: Double
    let descriptor: String
}

struct StatsScoreDataset: Codable, Hashable {
    let label: String
    let data: [Int]
}

struct StatsScoreDistribution: Codable, Hashable {
    let labels: [String]
    let datasets: [StatsScoreDataset]
    let average: Double?
    let totalScored: Int?
}

struct StatisticsResponse: Codable {
    let mediaCount: [String: Int]
    let statusTotals: [String: Int]
    let statusByType: [String: [String: Int]]
    let consumption: [StatsConsumption]
    let scoreDistribution: StatsScoreDistribution
    let topRated: [StatsTopRated]
}
