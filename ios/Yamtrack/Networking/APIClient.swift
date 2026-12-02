import Foundation

enum APIError: LocalizedError, Equatable {
    case invalidURL
    case unauthorized(String)
    case server(status: Int, message: String)
    case notAnAPI(String)
    case transport(String)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            "The server address is not a valid URL."
        case .unauthorized(let m):
            m
        case .server(_, let m):
            m
        case .notAnAPI(let m):
            m
        case .transport(let m):
            m
        case .decoding(let m):
            "Unexpected response from the server. \(m)"
        }
    }

    var isUnauthorized: Bool {
        if case .unauthorized = self { return true }
        return false
    }
}

/// Parses the date formats the API emits (ISO 8601 with/without fraction, or plain dates).
enum DateParsing {
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func parse(_ string: String) -> Date? {
        if let d = fractional.date(from: string) { return d }
        if let d = plain.date(from: string) { return d }
        return day(string)
    }

    /// A calendar day ("2026-12-04") interpreted in the local time zone.
    static func day(_ string: String) -> Date? {
        dayFormatter.date(from: String(string.prefix(10)))
    }

    static func dayString(_ date: Date) -> String { dayFormatter.string(from: date) }

    static func isoString(_ date: Date) -> String { plain.string(from: date) }
}

/// Small disk cache so screens render instantly with the last known data.
actor ResponseCache {
    static let shared = ResponseCache()
    private let dir: URL

    init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("api-cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func file(_ key: String) -> URL {
        let safe = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key
        return dir.appendingPathComponent(String(safe.prefix(200)))
    }

    func data(for key: String) -> Data? { try? Data(contentsOf: file(key)) }
    func store(_ data: Data, for key: String) { try? data.write(to: file(key), options: .atomic) }
    func clear() {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
}

/// Thin async/await client for the Yamtrack Mobile API.
final class APIClient: @unchecked Sendable {
    let baseURL: URL
    var token: String?
    var extraHeaders: [String: String]
    var onUnauthorized: (@Sendable () -> Void)?

    private let session: URLSession

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let s = try c.decode(String.self)
            if let date = DateParsing.parse(s) { return date }
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "Bad date \(s)")
        }
        return d
    }()

    init(baseURL: URL, token: String?, extraHeaders: [String: String] = [:]) {
        self.baseURL = baseURL
        self.token = token
        self.extraHeaders = extraHeaders
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 120
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
    }

    /// Normalizes what the user typed into the API root, e.g.
    /// "yamtrack-api.example.com" -> "https://yamtrack-api.example.com/api/v1/".
    static func normalize(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            s = "https://" + s
        }
        while s.hasSuffix("/") { s.removeLast() }
        if s.hasSuffix("/api/v1") { s += "/" }
        else if s.hasSuffix("/api") { s += "/v1/" }
        else { s += "/api/v1/" }
        return URL(string: s)
    }

    private func url(_ path: String, query: [String: String?] = [:]) throws -> URL {
        guard var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        else { throw APIError.invalidURL }
        let items = query.compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }
        if !items.isEmpty { comps.queryItems = items.sorted { $0.name < $1.name } }
        guard let u = comps.url else { throw APIError.invalidURL }
        return u
    }

    func get<T: Decodable>(_ path: String, query: [String: String?] = [:], as type: T.Type = T.self) async throws -> T {
        let data = try await raw("GET", path, query: query, body: nil)
        return try decode(data)
    }

    func post<T: Decodable>(_ path: String, body: [String: Any?] = [:], as type: T.Type = T.self) async throws -> T {
        let clean = body.compactMapValues { $0 }.mapValues { $0 is NSNull ? NSNull() : $0 }
        let data = try JSONSerialization.data(withJSONObject: clean)
        let response = try await raw("POST", path, body: data)
        return try decode(response)
    }

    func delete<T: Decodable>(_ path: String, as type: T.Type = T.self) async throws -> T {
        let response = try await raw("DELETE", path, body: nil)
        return try decode(response)
    }

    /// GET that returns the cached copy first (if any), then the fresh one.
    func cachedGet<T: Decodable>(_ path: String, query: [String: String?] = [:], as type: T.Type = T.self) -> AsyncThrowingStream<T, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let key = (try? self.url(path, query: query).absoluteString) ?? path
                if let cached = await ResponseCache.shared.data(for: key), let value: T = try? self.decode(cached) {
                    continuation.yield(value)
                }
                do {
                    let data = try await self.raw("GET", path, query: query, body: nil)
                    let value: T = try self.decode(data)
                    await ResponseCache.shared.store(data, for: key)
                    continuation.yield(value)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func decode<T: Decodable>(_ data: Data) throws -> T {
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch let DecodingError.keyNotFound(key, ctx) {
            throw APIError.decoding("Missing '\(key.stringValue)' at \(ctx.codingPath.map(\.stringValue).joined(separator: "."))")
        } catch let DecodingError.typeMismatch(_, ctx) {
            throw APIError.decoding("Type mismatch at \(ctx.codingPath.map(\.stringValue).joined(separator: "."))")
        } catch let DecodingError.valueNotFound(_, ctx) {
            throw APIError.decoding("Missing value at \(ctx.codingPath.map(\.stringValue).joined(separator: "."))")
        } catch {
            throw APIError.decoding(error.localizedDescription)
        }
    }

    private func raw(_ method: String, _ path: String, query: [String: String?] = [:], body: Data?) async throws -> Data {
        var request = URLRequest(url: try url(path, query: query))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        for (k, v) in extraHeaders where !k.isEmpty { request.setValue(v, forHTTPHeaderField: k) }
        request.httpBody = body

        let data: Data
        let response: URLResponse
        var attempt = 0
        while true {
            do {
                (data, response) = try await session.data(for: request)
                break
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as URLError {
                // Servers drop idle keep-alive connections; GETs are safe to retry.
                let retryable: Set<URLError.Code> = [.networkConnectionLost, .timedOut, .cannotConnectToHost]
                if method == "GET", attempt < 2, retryable.contains(error.code) {
                    attempt += 1
                    try await Task.sleep(for: .milliseconds(300 * attempt))
                    continue
                }
                if method != "GET", attempt == 0, error.code == .networkConnectionLost {
                    // The request never got a response on a stale connection; retry once.
                    attempt += 1
                    continue
                }
                throw APIError.transport(Self.describe(error))
            }
        }

        guard let http = response as? HTTPURLResponse else { throw APIError.transport("No response from server.") }
        let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        let isJSON = contentType.contains("json")

        if (200..<300).contains(http.statusCode) {
            guard isJSON else {
                throw APIError.notAnAPI("The server answered, but not with Yamtrack API data. Check that the address points to the yamtrack-api container (and that Pangolin auth is turned off for it).")
            }
            return data
        }

        let message = Self.errorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode).capitalized
        if http.statusCode == 401 {
            if isJSON {
                if token != nil { onUnauthorized?() }
                throw APIError.unauthorized(message)
            }
            throw APIError.notAnAPI("The request was blocked before reaching Yamtrack (HTTP 401). This usually means an auth proxy such as Pangolin is protecting the API address. Disable authentication for the API resource.")
        }
        if !isJSON {
            throw APIError.notAnAPI("HTTP \(http.statusCode) from server. Is the Yamtrack API sidecar running at this address?")
        }
        throw APIError.server(status: http.statusCode, message: message)
    }

    private static func errorMessage(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["error"] as? String
    }

    private static func describe(_ error: URLError) -> String {
        switch error.code {
        case .notConnectedToInternet: "You're offline."
        case .timedOut: "The server took too long to respond."
        case .cannotFindHost, .dnsLookupFailed: "Couldn't find that server. Check the address."
        case .cannotConnectToHost: "Couldn't connect to the server."
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
            "Secure connection failed. Check the server's HTTPS certificate."
        default: error.localizedDescription
        }
    }
}

extension URL {
    /// Yamtrack stores "no image" as a TMDB placeholder SVG; treat that as missing.
    static func poster(_ string: String?) -> URL? {
        guard let string, !string.isEmpty, !string.hasSuffix(".svg") else { return nil }
        return URL(string: string)
    }
}
