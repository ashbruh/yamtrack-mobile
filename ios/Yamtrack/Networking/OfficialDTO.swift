import Foundation

// Wire types for Yamtrack's official REST API (/api/v1/) and the fork's extras
// (/api/ext/v1/). Endpoints.swift converts them into the app's view models, so
// screens don't depend on the server's JSON shapes.

/// Official status codes: 0 Planning, 1 In progress, 2 Paused, 3 Completed, 4 Dropped.
extension TrackStatus {
    init?(code: Int?) {
        switch code {
        case 0: self = .planning
        case 1: self = .inProgress
        case 2: self = .paused
        case 3: self = .completed
        case 4: self = .dropped
        default: return nil
        }
    }

    var code: Int {
        switch self {
        case .planning: 0
        case .inProgress: 1
        case .paused: 2
        case .completed: 3
        case .dropped: 4
        }
    }
}

struct OPage<T: Decodable>: Decodable {
    struct Pagination: Decodable {
        let total: Int
        let limit: Int
        let offset: Int
        let next: String?
    }
    let pagination: Pagination
    let results: [T]
}

struct OItem: Decodable, Hashable {
    let mediaId: String
    let source: String
    let mediaType: MediaType
    let title: String
    let image: String?
    let seasonNumber: Int?
    let episodeNumber: Int?

    enum CodingKeys: String, CodingKey {
        case mediaId, source, mediaType, title, image, seasonNumber, episodeNumber
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try? c.decode(String.self, forKey: .mediaId) { mediaId = s }
        else { mediaId = String(try c.decode(Int.self, forKey: .mediaId)) }
        source = try c.decode(String.self, forKey: .source)
        mediaType = try c.decode(MediaType.self, forKey: .mediaType)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        image = try? c.decodeIfPresent(String.self, forKey: .image)
        seasonNumber = try? c.decodeIfPresent(Int.self, forKey: .seasonNumber)
        episodeNumber = try? c.decodeIfPresent(Int.self, forKey: .episodeNumber)
    }
}

/// A tracked (or untracked) media row: `id` is the item, `consumption_id` the entry.
struct OMedia: Decodable {
    let id: Int?
    let consumptionId: Int?
    let item: OItem
    let tracked: Bool?
    let createdAt: Date?
    let score: Double?
    let status: Int?
    let progress: Int?
    let progressedAt: Date?
    let startDate: Date?
    let endDate: Date?
    let notes: String?
    // Extras (/api/ext/v1/up_next)
    let mediaType: MediaType?
    let maxProgress: Int?
    let nextEvent: ONextEvent?
}

struct ONextEvent: Decodable {
    let datetime: Date
    let contentNumber: Int?
}

/// One consumption (watch/read/play) in a detail response.
struct OHistory: Decodable {
    let consumptionId: Int
    let created: Date?
    let score: Double?
    let progress: Int?
    let progressedAt: Date?
    let status: Int?
    let startDate: Date?
    let endDate: Date?
    let notes: String?
}

struct OComplete: Decodable {
    let id: Int?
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
    let related: [String: [ORelatedEntry]]?
    let tracked: Bool?
    let consumptions: [OHistory]
}

/// An entry of a detail's `related` block: either a media row (seasons, with
/// tracking) or a plain related title (recommendations, collection, ...).
struct ORelatedEntry: Decodable {
    let item: OItem?
    let mediaId: String?
    let source: String?
    let mediaType: MediaType?
    let title: String?
    let image: String?
    let seasonNumber: Int?
    let status: Int?
    let progress: Int?
    let score: Double?
    let consumptionId: Int?

    enum CodingKeys: String, CodingKey {
        case item, mediaId, source, mediaType, title, image, seasonNumber, status, progress, score, consumptionId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        item = try? c.decodeIfPresent(OItem.self, forKey: .item)
        if let s = try? c.decode(String.self, forKey: .mediaId) { mediaId = s }
        else if let i = try? c.decode(Int.self, forKey: .mediaId) { mediaId = String(i) }
        else { mediaId = nil }
        source = try? c.decodeIfPresent(String.self, forKey: .source)
        mediaType = try? c.decodeIfPresent(MediaType.self, forKey: .mediaType)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        image = try? c.decodeIfPresent(String.self, forKey: .image)
        seasonNumber = try? c.decodeIfPresent(Int.self, forKey: .seasonNumber)
        status = try? c.decodeIfPresent(Int.self, forKey: .status)
        progress = try? c.decodeIfPresent(Int.self, forKey: .progress)
        score = try? c.decodeIfPresent(Double.self, forKey: .score)
        consumptionId = try? c.decodeIfPresent(Int.self, forKey: .consumptionId)
    }
}

struct ORelated: Decodable {
    let mediaId: String
    let source: String
    let mediaType: MediaType
    let title: String?
    let image: String?

    enum CodingKeys: String, CodingKey { case mediaId, source, mediaType, title, image }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try? c.decode(String.self, forKey: .mediaId) { mediaId = s }
        else { mediaId = String(try c.decode(Int.self, forKey: .mediaId)) }
        source = try c.decode(String.self, forKey: .source)
        mediaType = try c.decode(MediaType.self, forKey: .mediaType)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        image = try? c.decodeIfPresent(String.self, forKey: .image)
    }
}

struct OEvent: Decodable {
    let id: Int
    let item: OItem
    let contentNumber: Int?
    let datetime: Date
}

struct OInfo: Decodable {
    let version: String?
    let timezone: String?
    let trackTime: Bool?
}

struct OListOwner: Decodable { let id: Int?; let username: String? }

struct OList: Decodable {
    let id: Int
    let name: String
    let description: String?
    let image: String?
    let owner: OListOwner?
    let collaborators: [OListOwner]?
    let itemsCount: Int?
    let latestUpdate: Date?
}

struct OListMembership: Decodable { let listId: Int }

struct OChange: Decodable {
    let field: String
    let oldValue: JSONValue?
    let newValue: JSONValue?
}

struct OChangeEntry: Decodable {
    let id: Int
    let timestamp: Date
    let changes: [OChange]
}

struct OStatsDataset: Decodable {
    let label: String?
    let data: [Double]
    let total: Int?
}

struct OStatsChart: Decodable {
    let labels: [String]
    let datasets: [OStatsDataset]
    let averageScore: Double?
    let totalScored: Int?
}

struct OTimelineItem: Decodable {
    let itemId: String?
    let title: String?
    let image: String?
    let mediaType: MediaType?
    let source: String?
    let score: Double?
}

struct OStats: Decodable {
    let mediaCount: [String: Int]
    let scoreDistribution: OStatsChart
    let statusDistribution: OStatsChart
    let topRated: [OTimelineItem]?
}

// MARK: Extras

struct ExtInfo: Decodable {
    let service: String
    let extVersion: String?
    let yamtrackVersion: String?
    let features: [String]?
}

struct ExtToken: Decodable { let token: String; let username: String }

struct ExtUpNext: Decodable {
    struct Section: Decodable { let status: String; let results: [OMedia] }
    let sections: [Section]
}

struct ExtSeason: Decodable {
    struct Watch: Decodable {
        let consumptionId: Int
        let endDate: Date?
        let notes: String?
    }
    struct Ep: Decodable {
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
