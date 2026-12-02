import SwiftUI

/// Media types Yamtrack knows about. The app focuses on TV, movies and anime
/// but decodes every type so nothing breaks if other types are tracked.
enum MediaType: String, Codable, CaseIterable, Identifiable, Hashable {
    case tv, season, episode, movie, anime, manga, game, book, comic, boardgame

    var id: String { rawValue }

    /// The types this app puts front and centre.
    static let primary: [MediaType] = [.tv, .movie, .anime]

    var label: String {
        switch self {
        case .tv: "TV Show"
        case .season: "Season"
        case .episode: "Episode"
        case .movie: "Movie"
        case .anime: "Anime"
        case .manga: "Manga"
        case .game: "Game"
        case .book: "Book"
        case .comic: "Comic"
        case .boardgame: "Board Game"
        }
    }

    var pluralLabel: String {
        switch self {
        case .tv: "TV Shows"
        case .season: "Seasons"
        case .episode: "Episodes"
        case .movie: "Movies"
        case .anime: "Anime"
        case .manga: "Manga"
        case .game: "Games"
        case .book: "Books"
        case .comic: "Comics"
        case .boardgame: "Board Games"
        }
    }

    var symbol: String {
        switch self {
        case .tv, .season, .episode: "tv"
        case .movie: "film"
        case .anime: "sparkles.tv"
        case .manga: "book.pages"
        case .game: "gamecontroller"
        case .book: "book"
        case .comic: "text.book.closed"
        case .boardgame: "dice"
        }
    }

    var tint: Color {
        switch self {
        case .tv, .season, .episode: Color(red: 0.36, green: 0.55, blue: 1.0)
        case .movie: Color(red: 0.98, green: 0.62, blue: 0.24)
        case .anime: Color(red: 0.93, green: 0.36, blue: 0.62)
        case .manga: Color(red: 0.55, green: 0.42, blue: 0.95)
        case .game: Color(red: 0.30, green: 0.78, blue: 0.55)
        case .book: Color(red: 0.85, green: 0.55, blue: 0.35)
        case .comic: Color(red: 0.95, green: 0.35, blue: 0.35)
        case .boardgame: Color(red: 0.40, green: 0.70, blue: 0.80)
        }
    }

    /// Unit used for progress ("episodes", "chapters", ...).
    var progressUnit: String {
        switch self {
        case .tv, .season, .episode, .anime: "episodes"
        case .movie: "watched"
        case .manga, .comic: "chapters"
        case .game: "minutes"
        case .book: "pages"
        case .boardgame: "plays"
        }
    }

    /// Whether the tracking form exposes a progress field for this type.
    var hasProgressField: Bool {
        switch self {
        case .movie, .tv, .season, .episode: false
        default: true
        }
    }

    /// Whether the tracking form exposes start/end dates for this type.
    var hasDateFields: Bool {
        switch self {
        case .tv, .season, .episode: false
        default: true
        }
    }

    /// Whether this type is searchable on its own (seasons/episodes are not).
    var isSearchable: Bool { self != .season && self != .episode }
}

enum TrackStatus: String, Codable, CaseIterable, Identifiable, Hashable {
    case completed = "Completed"
    case inProgress = "In progress"
    case planning = "Planning"
    case paused = "Paused"
    case dropped = "Dropped"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .completed: "Completed"
        case .inProgress: "In Progress"
        case .planning: "Planning"
        case .paused: "Paused"
        case .dropped: "Dropped"
        }
    }

    func label(for type: MediaType) -> String {
        switch (self, type) {
        case (.inProgress, .movie), (.inProgress, .tv), (.inProgress, .season), (.inProgress, .anime):
            "Watching"
        case (.inProgress, .manga), (.inProgress, .book), (.inProgress, .comic):
            "Reading"
        case (.inProgress, .game), (.inProgress, .boardgame):
            "Playing"
        case (.planning, .movie), (.planning, .tv), (.planning, .season), (.planning, .anime):
            "Plan to Watch"
        default:
            label
        }
    }

    var symbol: String {
        switch self {
        case .completed: "checkmark.circle.fill"
        case .inProgress: "play.circle.fill"
        case .planning: "bookmark.circle.fill"
        case .paused: "pause.circle.fill"
        case .dropped: "xmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .completed: .green
        case .inProgress: .blue
        case .planning: .purple
        case .paused: .orange
        case .dropped: .red
        }
    }
}

/// Library filter, including the "All" pseudo status.
enum StatusFilter: String, CaseIterable, Identifiable, Hashable {
    case all = "All"
    case inProgress = "In progress"
    case planning = "Planning"
    case completed = "Completed"
    case paused = "Paused"
    case dropped = "Dropped"

    var id: String { rawValue }

    var status: TrackStatus? { TrackStatus(rawValue: rawValue) }

    func label(for type: MediaType) -> String {
        status?.label(for: type) ?? "All"
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case title, score, progress
    case startDate = "start_date"
    case endDate = "end_date"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .title: "Title"
        case .score: "Rating"
        case .progress: "Progress"
        case .startDate: "Start Date"
        case .endDate: "End Date"
        }
    }
}

enum HomeSort: String, CaseIterable, Identifiable {
    case upcoming, recent, completion
    case episodesLeft = "episodes_left"
    case title

    var id: String { rawValue }

    var label: String {
        switch self {
        case .upcoming: "Upcoming"
        case .recent: "Recently Watched"
        case .completion: "Completion"
        case .episodesLeft: "Episodes Left"
        case .title: "Title"
        }
    }
}
