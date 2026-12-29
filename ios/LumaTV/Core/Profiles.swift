import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Exists only while a viewer is comparing the two words on the approval screen.
struct PendingLink: Sendable, Equatable {
    fileprivate let ticket: String
    let phrase: String
    let expiresAt: Date
}

struct ProfileSource: Equatable, Sendable {
    let id: String
    let version: Int
    let kind: String
    let url: String
    let username: String
    let password: String
    let epg: String

    var usesHTTP: Bool {
        [url, epg].contains { $0.lowercased().hasPrefix("http:") }
    }
}

/// Persist this grant in the Keychain. Fetch the current service on every open so
/// revocation, service reassignment and password changes take effect on this phone.
struct LinkedProfile: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let name: String
    fileprivate let token: String
    let revision: Int64
    let sourceID: String
    let sourceVersion: Int
    let favourites: Set<String>
    let hidden: Set<String>
    let preview: Bool
    let accent: String
    fileprivate(set) var source: ProfileSource?

    private enum CodingKeys: String, CodingKey {
        case id, name, token, revision, sourceID, sourceVersion, favourites, hidden, preview, accent
    }

    var grantOnly: Self {
        var grant = self
        grant.source = nil
        return grant
    }
}

struct ProfileChanges: Sendable {
    var hidden: Set<String>?
    var preview: Bool?
    var accent: String?
    var favouriteLabels: [String: String]?
}

enum ProfileError: LocalizedError, Equatable, Sendable {
    case invalidCode, invalidDevice, expired, revoked, otherHousehold, throttled
    case connection, malformed, tooLarge, conflict

    var errorDescription: String? {
        switch self {
        case .invalidCode: return "Enter the six digits shown in Luma Profiles."
        case .invalidDevice: return "Enter a device name of up to 50 characters."
        case .expired: return "Approval expired or was declined. Enter the code again."
        case .revoked: return "This profile has expired or been unlinked. Link it again to continue."
        case .otherHousehold: return "Unlink the other household’s profiles from this iPhone first."
        case .throttled: return "Please wait a minute before trying again."
        case .connection: return "Couldn’t reach Luma Profiles. Check your connection and try again."
        case .malformed: return "Luma Profiles returned an invalid profile. Check the assigned service."
        case .tooLarge: return "Too many settings to sync. Try fewer favourites or categories."
        case .conflict: return "The profile changed on another device. Refresh it and try again."
        }
    }
}

/// Wire contract used by Luma TV v0.2.6. Only the first-party endpoint receives
/// approval codes and grants. TV service credentials never go into a sync request.
struct ProfileClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)
    private let transport: Transport
    private static let limit = 1_048_576
    private static let colours = ["Mint", "Sky", "Blue", "Violet", "Rose", "Coral", "Gold", "Lime"]

    init() {
        transport = { try await Self.send($0) }
    }

    init(transport: @escaping Transport) {
        self.transport = transport
    }

    func start(code: String, device: String, installation: String) async throws -> PendingLink {
        guard code.utf8.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw ProfileError.invalidCode
        }
        guard Self.valid(device, 50), UUID(uuidString: installation) != nil else {
            throw ProfileError.invalidDevice
        }
        let (data, _) = try await request(Request(action: "start", code: code, device: device, installation: installation))
        let reply = try decode(Challenge.self, from: data)
        guard Self.valid(reply.ticket, 4096), Self.valid(reply.phrase, 80) else { throw ProfileError.malformed }
        let seconds = min(300, max(1, reply.expiresIn ?? 300))
        return PendingLink(ticket: reply.ticket, phrase: reply.phrase, expiresAt: Date().addingTimeInterval(Double(seconds)))
    }

    /// The caller polls every four seconds while the confirmation sheet is visible.
    func poll(_ link: PendingLink) async throws -> LinkedProfile? {
        guard link.expiresAt > Date() else { throw ProfileError.expired }
        let (data, _) = try await request(Request(action: "poll", ticket: link.ticket))
        switch try decode(Approval.self, from: data).status {
        case "pending": return nil
        case "approved": return try profile(from: data, previous: nil)
        default: throw ProfileError.expired
        }
    }

    /// By default this only pulls changes. A write includes just the fields the
    /// viewer changed. Other settings, such as Fire TV's rail width, stay intact.
    func sync(_ profile: LinkedProfile, favourites: Set<String>? = nil,
              settings: ProfileChanges = .init()) async throws -> LinkedProfile {
        let patch = Patch(
            favourites: favourites == profile.favourites ? nil : favourites?.sorted(),
            hidden: settings.hidden == profile.hidden ? nil : settings.hidden?.sorted(),
            preview: settings.preview == profile.preview ? nil : settings.preview,
            accent: settings.accent == profile.accent ? nil : settings.accent
        )
        let (remote, conflict) = try await exchange(profile, patch, settings.favouriteLabels)
        guard conflict, !patch.isEmpty else { return remote }
        guard remote.sourceID == profile.sourceID, remote.sourceVersion == profile.sourceVersion else {
            return remote
        }
        // A different device changed this revision. Reapply just this iPhone's
        // additions and removals to the new baseline, then retry at most once.
        func merge(_ edit: [String]?, _ base: Set<String>, _ latest: Set<String>) -> [String]? {
            guard let edit else { return nil }
            let wanted = Set(edit)
            let merged = latest.union(wanted.subtracting(base)).subtracting(base.subtracting(wanted))
            return merged == latest ? nil : merged.sorted()
        }
        if let accent = patch.accent, remote.accent != profile.accent, remote.accent != accent {
            throw ProfileError.conflict
        }
        let merged = Patch(
            favourites: merge(patch.favourites, profile.favourites, remote.favourites),
            hidden: merge(patch.hidden, profile.hidden, remote.hidden),
            preview: patch.preview == remote.preview ? nil : patch.preview,
            accent: patch.accent == remote.accent ? nil : patch.accent
        )
        guard !merged.isEmpty else { return remote }
        let (result, retryConflict) = try await exchange(remote, merged, settings.favouriteLabels)
        guard !retryConflict else { throw ProfileError.conflict }
        return result
    }

    func unlink(_ profile: LinkedProfile) async throws {
        _ = try await request(Request(action: "unlink", token: profile.token))
    }

    private struct Patch: Encodable {
        let favourites: [String]?
        let hidden: [String]?
        let preview: Bool?
        let accent: String?
        var isEmpty: Bool { favourites == nil && hidden == nil && preview == nil && accent == nil }
    }

    private func exchange(_ grant: LinkedProfile, _ patch: Patch,
                          _ names: [String: String]?) async throws -> (LinkedProfile, Bool) {
        if let accent = patch.accent, !Self.colours.contains(accent) { throw ProfileError.malformed }
        if let hidden = patch.hidden {
            guard hidden.count <= 1000 else { throw ProfileError.tooLarge }
            guard hidden.allSatisfy(Self.validGroup) else { throw ProfileError.malformed }
        }
        var labels: [String: String] = [:]
        if let favourites = patch.favourites {
            guard favourites.count <= 1000 else { throw ProfileError.tooLarge }
            guard favourites.allSatisfy(Self.validID) else { throw ProfileError.malformed }
            for id in favourites {
                guard let name = names?[id], Self.validLabel(name, 96) else { continue }
                labels[id] = name
                if labels.count == 150 { break }
            }
        }
        let (data, conflict) = try await request(Request(
            action: "sync", token: grant.token, revision: grant.revision, changes: patch,
            favouriteLabels: patch.favourites == nil ? nil : labels
        ))
        return (try profile(from: data, previous: grant), conflict)
    }

    private struct Request: Encodable {
        let action: String
        var code: String?
        var device: String?
        var installation: String?
        var ticket: String?
        var token: String?
        var revision: Int64?
        var changes: Patch?
        var favouriteLabels: [String: String]?
    }

    private struct Challenge: Decodable {
        let ticket: String
        let phrase: String
        let expiresIn: Int?
    }

    private struct Approval: Decodable { let status: String }

    private struct Viewer: Decodable {
        let id: String
        let name: String
        let favourites: [String]?
        let hidden: [String]?
        let preview: Bool?
        let accent: String?
    }

    private struct Service: Decodable {
        let id: String
        let version: Int?
        let kind: String
        let url: String
        let username: String?
        let password: String?
        let epg: String?
    }

    private struct Snapshot: Decodable {
        let profile: Viewer
        let revision: Int64
        let token: String?
        let source: Service?

        enum CodingKeys: CodingKey { case profile, revision, token, source }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            profile = try fields.decode(Viewer.self, forKey: .profile)
            revision = try fields.decode(Int64.self, forKey: .revision)
            token = try fields.decodeIfPresent(String.self, forKey: .token)
            // Explicit null means the household hasn't assigned a service.
            source = try fields.decode(Service?.self, forKey: .source)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw ProfileError.malformed }
    }

    private static func valid(_ value: String, _ limit: Int) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf16.count <= limit
            && value.rangeOfCharacter(from: .controlCharacters) == nil
    }

    private static func validID(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Treat provider-supplied labels as untrusted. Never send a playlist address,
    /// account field, email or IP literal to the household as a channel name.
    private static func validLabel(_ value: String, _ limit: Int) -> Bool {
        let pattern = #"(?i)//|%3a%2f|www\.|\S+@\S+|\b(?:pass(?:word)?|user(?:name)?|token|api_key)\s*[:=]|\b[\w.-]+\.[a-z]{2,}(?:/|:\d+)|\b(?:\d{1,3}\.){3}\d{1,3}\b|/(?:live|movie|series)/|\.(?:m3u8?|php)\b"#
        return valid(value, limit) && value.range(of: pattern, options: .regularExpression) == nil
    }

    private static func validGroup(_ value: String) -> Bool {
        !["__proto__", "prototype", "constructor"].contains(value) && validLabel(value, 256)
    }

    private func address(_ value: String, server: Bool = false) throws -> String {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.valid(text, 16_384), let parts = URLComponents(string: text),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              (1...65535).contains(parts.port ?? 443),
              !server || (parts.query == nil && parts.fragment == nil)
        else { throw ProfileError.malformed }
        return text
    }

    private func source(_ service: Service) throws -> ProfileSource {
        guard Self.valid(service.id, 128), service.kind == "Xtream" || service.kind == "M3U" else {
            throw ProfileError.malformed
        }
        let xtream = service.kind == "Xtream"
        let username = xtream ? service.username ?? "" : ""
        let password = xtream ? service.password ?? "" : ""
        if xtream {
            for part in [username, password] where !Self.valid(part, 1024) || part == "." || part == ".." {
                throw ProfileError.malformed
            }
        }
        let epg = service.epg ?? ""
        return ProfileSource(
            id: service.id, version: service.version ?? 1, kind: service.kind,
            url: try address(service.url, server: xtream), username: username,
            password: password, epg: epg.isEmpty ? "" : try address(epg)
        )
    }

    private func profile(from data: Data, previous: LinkedProfile?) throws -> LinkedProfile {
        let reply = try decode(Snapshot.self, from: data)
        let viewer = reply.profile
        guard let token = reply.token ?? previous?.token, Self.valid(token, 4096),
              Self.valid(viewer.id, 128), Self.valid(viewer.name, 100), reply.revision >= 0,
              previous == nil || previous?.id == viewer.id
        else { throw ProfileError.malformed }
        let service = try reply.source.map(source)
        let prior = previous?.sourceID == (service?.id ?? "") ? previous : nil
        let favourites = viewer.favourites.map { Set($0) } ?? prior?.favourites ?? []
        let hidden = viewer.hidden.map { Set($0) } ?? prior?.hidden ?? []
        guard favourites.count <= 1000, favourites.allSatisfy(Self.validID), hidden.count <= 1000,
              hidden.allSatisfy(Self.validGroup)
        else { throw ProfileError.malformed }
        let accent = viewer.accent ?? prior?.accent ?? "Mint"
        return LinkedProfile(
            id: viewer.id, name: viewer.name, token: token, revision: reply.revision,
            sourceID: service?.id ?? "", sourceVersion: service?.version ?? 0,
            favourites: favourites, hidden: hidden, preview: viewer.preview ?? prior?.preview ?? true,
            accent: Self.colours.contains(accent) ? accent : "Mint", source: service
        )
    }

    private func request(_ payload: Request) async throws -> (Data, Bool) {
        let body = try JSONEncoder().encode(payload)
        guard body.count <= Self.limit else { throw ProfileError.tooLarge }
        var request = URLRequest(url: URL(string: "https://luma.grwst.one/api/tv")!)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let data: Data
        let status: Int
        do {
            try Task.checkCancellation()
            (data, status) = try await transport(request)
            try Task.checkCancellation()
        } catch let error as ProfileError {
            throw error
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw ProfileError.connection
        }
        guard data.count <= Self.limit else { throw ProfileError.tooLarge }
        switch status {
        case 200..<300: return (data, false)
        case 409 where payload.action == "sync": return (data, true)
        case 400 where payload.action == "start": throw ProfileError.invalidCode
        case 403 where payload.action == "start" || payload.action == "poll": throw ProfileError.otherHousehold
        case 401, 403: throw ProfileError.revoked
        case 410: throw ProfileError.expired
        case 413: throw ProfileError.tooLarge
        case 429: throw ProfileError.throttled
        default: throw ProfileError.connection
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func send(_ request: URLRequest) async throws -> (Data, Int) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 25
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        #if canImport(FoundationNetworking)
        let (data, response) = try await session.data(for: request)
        #else
        let (bytes, response) = try await session.bytes(for: request)
        guard response.expectedContentLength <= Int64(limit) else { throw ProfileError.tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw ProfileError.tooLarge }
            data.append(byte)
        }
        #endif
        guard let http = response as? HTTPURLResponse else { throw ProfileError.connection }
        return (data, http.statusCode)
    }
}
