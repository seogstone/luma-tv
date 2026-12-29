import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum ServiceError: LocalizedError, Equatable {
    case invalidAddress, credentials, redirect, connection, denied, largeFile, noService, missingSample, storage
    var errorDescription: String? {
        switch self {
        case .invalidAddress: return "Use a full HTTPS address without a fragment or embedded user information. Ask your service for its secure address."
        case .credentials: return "Enter both your username and password and a server address without a query."
        case .redirect: return "Your service redirected to a different server. Check the final HTTPS address and port with your provider."
        case .connection: return "Couldn’t reach the service. Check your connection and the service address."
        case .denied: return "Access denied. Check your service details or contact your provider."
        case .largeFile: return "The service returned too much data. Ask for a smaller feed."
        case .noService: return "This profile has no TV service yet. Assign one in Luma Profiles, then refresh."
        case .missingSample: return "The offline sample is missing from this build."
        case .storage: return "Couldn’t access the iPhone Keychain. Unlock the phone and try again."
        }
    }
}

struct Service: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable { case xtream = "Xtream", playlist = "M3U" }
    let kind: Kind
    let server: URL
    let username: String
    let password: String
    let guideURL: URL?

    init(kind: Kind, address: String, username: String = "", password: String = "", epg: String = "") throws {
        func secureURL(_ text: String) throws -> URL {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard value.utf8.count <= 16_384, !value.contains(where: \.isWhitespace),
                  !value.contains("\\"), let url = URL(string: value), isAllowed(url)
            else { throw ServiceError.invalidAddress }
            return url
        }
        var base = try secureURL(address)
        if kind == .xtream {
            guard base.query == nil, [username, password].allSatisfy({
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 1024 &&
                $0 != "." && $0 != ".." && $0.rangeOfCharacter(from: .controlCharacters) == nil
            }) else { throw ServiceError.credentials }
            if ["get.php", "player_api.php"].contains(base.lastPathComponent.lowercased()) {
                base.deleteLastPathComponent()
            }
        }
        self.kind = kind
        server = base
        self.username = kind == .xtream ? username : ""
        self.password = kind == .xtream ? password : ""
        guideURL = epg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : try secureURL(epg)
    }

    init(source: ProfileSource?) throws {
        guard let source, let kind = Kind(rawValue: source.kind) else { throw ServiceError.noService }
        try self.init(kind: kind, address: source.url, username: source.username, password: source.password, epg: source.epg)
    }

    enum Endpoint {
        case streams, categories, playlist, xmltv
    }

    func endpoint(_ endpoint: Endpoint) throws -> URL {
        guard kind == .xtream else { return server }
        let path: String
        var query = [URLQueryItem(name: "username", value: username), URLQueryItem(name: "password", value: password)]
        switch endpoint {
        case .streams, .categories:
            path = "player_api.php"
            query.append(URLQueryItem(name: "action", value: endpoint == .streams ? "get_live_streams" : "get_live_categories"))
        case .playlist:
            path = "get.php"
            query += [URLQueryItem(name: "type", value: "m3u_plus"), URLQueryItem(name: "output", value: "m3u8")]
        case .xmltv:
            path = "xmltv.php"
        }
        guard var parts = URLComponents(url: server.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        else { throw ServiceError.invalidAddress }
        parts.queryItems = query
        // PHP treats an unescaped + as a space in form query strings.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url, isAllowed(url) else { throw ServiceError.invalidAddress }
        return url
    }
}

struct Catalogue: Sendable {
    let channels: [Channel]
    let guideURL: URL?
    var guide = Guide(programmes: [])

    static func sample(file: URL, now: Date = .now) -> Self {
        let stations = [
            ("Northlight", "Documentary", ["Aurora watch", "Icebound", "The blue hour"]),
            ("Stadium", "Sports", ["Final whistle", "Inside the game", "The long run"]),
            ("Meridian", "News", ["World report", "The briefing", "Newsroom"]),
            ("Field Notes", "Documentary", ["Wild coast", "In the canopy", "Tidal pools"]),
            ("Relay", "Sports", ["Trackside", "City marathon", "Road to the final"]),
            ("Studio Nine", "Entertainment", ["Evening sessions", "Story club", "Open studio"]),
            ("Orbit", "Documentary", ["Into starlight", "Neighbouring worlds", "Beyond Earth"]),
            ("Front Page", "News", ["Headlines", "Across the globe", "News review"])
        ]
        var programmes = [Programme]()
        let channels = stations.enumerated().map { index, item in
            let id = "sample-\(index)"
            let duration = Double(1800 + 900 * (index % 3))
            let from = floor(now.timeIntervalSince1970 / duration) * duration
            for slot in 0..<54 {
                let start = Date(timeIntervalSince1970: from + duration * Double(slot))
                programmes.append(Programme(channelID: id, title: item.2[slot % item.2.count],
                    start: start, end: start.addingTimeInterval(duration), summary: "Fictional listing. All sample channels play the same short, silent video."))
            }
            return Channel(id: id, name: item.0, category: item.1, url: file)
        }
        return Catalogue(channels: channels, guideURL: nil, guide: Guide(programmes: programmes))
    }
}

private final class ProviderRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let original = task.originalRequest?.url, let next = request.url,
              Provider.sameOrigin(original, next) else { completionHandler(nil); return }
        completionHandler(request)
    }
}

struct Provider: Sendable {
    typealias Fetch = @Sendable (URL, Int) async throws -> Data
    private let fetch: Fetch

    init(fetch: @escaping Fetch = { try await Self.download($0, limit: $1) }) { self.fetch = fetch }

    static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        isAllowed(lhs) && isAllowed(rhs) && lhs.host?.lowercased() == rhs.host?.lowercased() &&
        (lhs.port ?? 443) == (rhs.port ?? 443)
    }

    func load(_ service: Service) async throws -> Catalogue {
        if service.kind == .xtream {
            do {
                let streams = try await fetch(service.endpoint(.streams), 32_000_000)
                let groups = try? await fetch(service.endpoint(.categories), 2_000_000)
                try Task.checkCancellation()
                let channels = try Playlist.xtream(streams: streams, categories: groups, server: service.server,
                    username: service.username, password: service.password)
                return Catalogue(channels: channels, guideURL: try service.guideURL ?? service.endpoint(.xmltv))
            } catch ServiceError.denied { throw ServiceError.denied }
            catch ServiceError.redirect { throw ServiceError.redirect }
            catch {
                try Task.checkCancellation()
                // Some servers offer a playlist export but no catalogue API.
            }
        }
        let url = try service.endpoint(.playlist)
        let parsed = try Playlist.parse(try await fetch(url, 32_000_000), relativeTo: url)
        let embedded = parsed.guideURL.flatMap { Self.sameOrigin(url, $0) ? $0 : nil }
        let guide = try service.guideURL ?? embedded ?? (service.kind == .xtream ? service.endpoint(.xmltv) : nil)
        return Catalogue(channels: parsed.channels, guideURL: guide)
    }

    func listings(_ url: URL) async throws -> Guide {
        try Guide.parse(try await fetch(url, 64_000_000))
    }

    static func download(_ url: URL, limit: Int) async throws -> Data {
        guard isAllowed(url) else { throw ServiceError.invalidAddress }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 90
        let session = URLSession(configuration: config, delegate: ProviderRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            try Task.checkCancellation()
            #if canImport(FoundationNetworking)
            let (bytes, response) = try await session.data(from: url)
            #else
            let (bytes, response) = try await session.bytes(from: url)
            #endif
            guard let http = response as? HTTPURLResponse else { throw ServiceError.connection }
            switch http.statusCode {
            case 200..<300: break
            case 300..<400: throw ServiceError.redirect
            case 401, 403: throw ServiceError.denied
            default: throw ServiceError.connection
            }
            guard response.expectedContentLength <= Int64(limit) else { throw ServiceError.largeFile }
            #if canImport(FoundationNetworking)
            guard bytes.count <= limit else { throw ServiceError.largeFile }
            return bytes
            #else
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw ServiceError.largeFile }
                data.append(byte)
            }
            return data
            #endif
        } catch let error as ServiceError { throw error }
        catch { try Task.checkCancellation(); throw ServiceError.connection }
    }
}
