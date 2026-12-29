import SwiftUI
import Observation

enum AppTab: String, Hashable, CaseIterable {
    case home, calendar, search, library, more
}

enum Route: Hashable {
    case media(MediaRef)
    case season(MediaRef, Int)
    case episode(MediaRef, season: Int, episode: Int)
    case list(CustomListInfo)
    case lists
    case statistics
    case notificationSettings
    case history(MediaRef, MediaType)
    case library(MediaType)
}

extension Route {
    /// Same screen regardless of the cached title/image carried in the refs.
    func isSamePage(as other: Route) -> Bool {
        func key(_ ref: MediaRef) -> String { "\(ref.source)|\(ref.mediaType.rawValue)|\(ref.mediaId)" }
        switch (self, other) {
        case let (.media(a), .media(b)): return key(a) == key(b)
        case let (.season(a, s1), .season(b, s2)): return key(a) == key(b) && s1 == s2
        case let (.episode(a, s1, e1), .episode(b, s2, e2)): return key(a) == key(b) && s1 == s2 && e1 == e2
        default: return self == other
        }
    }

    /// Where tapping an upcoming release should go: the episode page for TV
    /// episodes, otherwise the title's own page (anime episodes have no page).
    static func forEvent(_ event: EventInfo) -> Route? {
        guard let item = event.item else { return nil }
        if item.mediaType == .season, let season = item.seasonNumber {
            let show = MediaRef(source: item.source, mediaType: .tv, mediaId: item.mediaId, title: item.title, image: item.image)
            if let number = event.contentNumber {
                return .episode(show, season: season, episode: number)
            }
            return .season(show, season)
        }
        return .media(item.ref)
    }
}

struct Toast: Identifiable, Equatable {
    enum Style { case success, info, warning, error }
    let id = UUID()
    let style: Style
    let message: String
}

/// App-wide state: session, navigation and transient UI feedback.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    // Session
    private(set) var serverAddress: String
    private(set) var user: UserInfo?
    private(set) var api: APIClient?
    var isSignedIn: Bool { api?.token != nil }

    // Navigation
    var selectedTab: AppTab = .home
    var paths: [AppTab: [Route]] = Dictionary(uniqueKeysWithValues: AppTab.allCases.map { ($0, []) })

    // Feedback
    var toasts: [Toast] = []

    /// Search requested through a deep link (consumed by SearchView).
    var pendingSearch: (query: String, type: MediaType?)?

    /// Bumped after any change to tracking data so visible screens reload.
    private(set) var dataVersion = 0

    private static let addressKey = "serverAddress"
    private static let headersKey = "extraHeaders"
    private static let userKey = "cachedUser"

    var extraHeaders: [String: String] {
        get { (UserDefaults.standard.dictionary(forKey: Self.headersKey) as? [String: String]) ?? [:] }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.headersKey)
            api?.extraHeaders = newValue
        }
    }

    private init() {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "ytResetState") {
            Keychain.set(nil, for: "token")
            UserDefaults.standard.removeObject(forKey: Self.userKey)
            UserDefaults.standard.removeObject(forKey: Self.addressKey)
        }
        #endif
        serverAddress = UserDefaults.standard.string(forKey: Self.addressKey) ?? ""
        if let data = UserDefaults.standard.data(forKey: Self.userKey) {
            user = try? APIClient.decoder.decode(UserInfo.self, from: data)
        }
        if let token = Keychain.get("token"), let url = APIClient.normalize(serverAddress) {
            api = makeClient(url: url, token: token)
        }
    }

    private func makeClient(url: URL, token: String?) -> APIClient {
        let client = APIClient(baseURL: url, token: token, extraHeaders: extraHeaders)
        client.currentUsername = user?.username
        client.onUnauthorized = {
            Task { @MainActor in AppModel.shared.handleExpiredSession() }
        }
        return client
    }

    // MARK: Auth

    /// Verifies the address is a Yamtrack server with its API turned on. Returns the normalized URL.
    func probe(address: String) async throws -> (URL, PingResponse) {
        guard let url = APIClient.normalize(address) else { throw APIError.invalidURL }
        let client = makeClient(url: url, token: nil)
        do {
            return (url, try await client.ping())
        } catch APIError.server(status: 404, let message) {
            if message.localizedCaseInsensitiveContains("disabled") {
                throw APIError.notAnAPI("Yamtrack's API is turned off on this server. Set API_ENABLED=True in the Yamtrack container's environment and restart it.")
            }
            throw APIError.notAnAPI("No Yamtrack API at this address (HTTP 404). Check the address, and that the server runs Yamtrack 0.27 or newer.")
        }
    }

    func signIn(address: String, username: String, password: String) async throws {
        let (url, _) = try await probe(address: address)
        let client = makeClient(url: url, token: nil)
        let response = try await client.login(username: username, password: password)
        complete(address: address, url: url, response: response)
    }

    func signIn(address: String, userToken: String) async throws {
        let (url, _) = try await probe(address: address)
        let client = makeClient(url: url, token: nil)
        let response = try await client.login(userToken: userToken)
        complete(address: address, url: url, response: response)
    }

    private func complete(address: String, url: URL, response: LoginResponse) {
        serverAddress = address
        UserDefaults.standard.set(address, forKey: Self.addressKey)
        Keychain.set(response.token, for: "token")
        setUser(response.user)
        api = makeClient(url: url, token: response.token)
        Haptics.success()
        Task { await NotificationScheduler.shared.refresh(reason: "sign-in") }
    }

    func signOut() {
        Keychain.set(nil, for: "token")
        UserDefaults.standard.removeObject(forKey: Self.userKey)
        api = nil
        user = nil
        paths = Dictionary(uniqueKeysWithValues: AppTab.allCases.map { ($0, []) })
        selectedTab = .home
        Task {
            await ResponseCache.shared.clear()
            await MetadataCache.shared.clear()
            await NotificationScheduler.shared.removeAll()
        }
    }

    private func handleExpiredSession() {
        guard api != nil else { return }
        signOut()
        show(.warning, "Your session expired. Please sign in again.")
    }

    #if DEBUG
    /// Development helper: `-ytServer <url> -ytUser <name> -ytPass <password>` launch arguments.
    func debugAutoSignIn() async {
        let defaults = UserDefaults.standard
        if !isSignedIn, let server = defaults.string(forKey: "ytServer"),
           let user = defaults.string(forKey: "ytUser"), let pass = defaults.string(forKey: "ytPass") {
            try? await signIn(address: server, username: user, password: pass)
        }
        if let open = defaults.string(forKey: "ytOpen"), let url = URL(string: open) {
            for part in open.components(separatedBy: "|") {
                if let u = URL(string: part) { handle(url: u) }
                try? await Task.sleep(for: .milliseconds(600))
            }
            _ = url
        }
    }
    #endif

    func refreshUser() async {
        guard let api else { return }
        if let me = try? await api.me(username: user?.username) {
            setUser(me)
            showServerMessages(me.messages)
        }
    }

    private func setUser(_ user: UserInfo) {
        self.user = user
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(user) {
            UserDefaults.standard.set(data, forKey: Self.userKey)
        }
    }

    /// Media types the user has enabled in Yamtrack, limited to what this app shows.
    var browsableTypes: [MediaType] {
        let enabled = Set(user?.enabledTypes ?? MediaType.primary)
        let ordered: [MediaType] = [.tv, .movie, .anime, .manga, .game, .book, .comic, .boardgame]
        let result = ordered.filter { enabled.contains($0) }
        return result.isEmpty ? MediaType.primary : result
    }

    // MARK: Mutations

    /// Call after any successful change so lists refresh and alerts reschedule.
    func didMutate(messages: [ServerMessage]? = nil) {
        dataVersion += 1
        showServerMessages(messages)
        NotificationScheduler.shared.scheduleRefreshSoon()
    }

    func showServerMessages(_ messages: [ServerMessage]?) {
        for m in messages ?? [] {
            let style: Toast.Style = switch m.level {
            case "success": .success
            case "warning": .warning
            case "error": .error
            default: .info
            }
            show(style, m.message)
        }
    }

    // MARK: Feedback

    func show(_ style: Toast.Style, _ message: String) {
        let toast = Toast(style: style, message: message)
        withAnimation(.spring(duration: 0.35)) { toasts.append(toast) }
        Task {
            try? await Task.sleep(for: .seconds(style == .error ? 5 : 3.2))
            withAnimation(.easeOut(duration: 0.25)) { toasts.removeAll { $0.id == toast.id } }
        }
    }

    func show(error: Error) {
        if error is CancellationError { return }
        if let api = error as? APIError, api.isUnauthorized { return }
        show(.error, error.localizedDescription)
    }

    // MARK: Navigation

    func open(_ route: Route, in tab: AppTab? = nil) {
        let target = tab ?? selectedTab
        selectedTab = target
        paths[target, default: []].append(route)
    }

    /// Jump to a related page: pops back to it if it's already in this tab's
    /// stack (no duplicate screens), otherwise pushes it.
    func show(_ route: Route) {
        let tab = selectedTab
        var stack = paths[tab] ?? []
        if let index = stack.lastIndex(where: { $0.isSamePage(as: route) }) {
            stack.removeSubrange((index + 1)...)
            paths[tab] = stack
        } else {
            paths[tab] = stack + [route]
        }
    }

    /// Swap the current screen for another (e.g. next episode, other season).
    func replaceTop(with route: Route) {
        let tab = selectedTab
        var stack = paths[tab] ?? []
        if !stack.isEmpty { stack.removeLast() }
        paths[tab] = stack + [route]
    }

    func popToRoot(_ tab: AppTab) {
        paths[tab] = []
    }

    func handle(url: URL) {
        guard url.scheme == "yamtrack" else { return }
        // yamtrack://tab/<home|calendar|search|library|more>
        if url.host == "tab", let tab = AppTab(rawValue: url.lastPathComponent) {
            selectedTab = tab
            popToRoot(tab)
            return
        }
        // yamtrack://search?q=<query>&type=<media type>
        if url.host == "search" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let q = items.first { $0.name == "q" }?.value ?? ""
            let t = items.first { $0.name == "type" }?.value.flatMap(MediaType.init(rawValue:))
            popToRoot(.search)
            selectedTab = .search
            pendingSearch = (q, t)
            return
        }
        // yamtrack://route/<lists|statistics|alerts>
        if url.host == "route" {
            switch url.lastPathComponent {
            case "lists": open(.lists, in: .more)
            case "statistics": open(.statistics, in: .more)
            case "alerts": open(.notificationSettings, in: .more)
            default: break
            }
            return
        }
        // yamtrack://media/<source>/<type>/<id>[?season=N[&episode=M]]
        guard url.host == "media" else { return }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 3, let type = MediaType(rawValue: parts[1]) else { return }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let season = query.first { $0.name == "season" }?.value.flatMap(Int.init)
        let episode = query.first { $0.name == "episode" }?.value.flatMap(Int.init)
        let ref = MediaRef(source: parts[0], mediaType: type, mediaId: parts[2])
        popToRoot(.home)
        if let season, let episode {
            open(.episode(ref, season: season, episode: episode), in: .home)
        } else if let season {
            open(.season(ref, season), in: .home)
        } else {
            open(.media(ref), in: .home)
        }
    }
}
