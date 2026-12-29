import SwiftUI

enum Page: Identifiable {
    case profiles, provider, guide, customise, updates, schedule(Channel)
    var id: String {
        switch self {
        case .profiles: return "profiles"
        case .provider: return "provider"
        case .guide: return "guide"
        case .customise: return "customise"
        case .updates: return "updates"
        case .schedule(let channel): return "schedule-\(channel.id)"
        }
    }
}

@MainActor
final class Session: ObservableObject {
    @Published private(set) var library = Library()
    @Published private(set) var catalogue: Catalogue?
    @Published private(set) var history = [Channel]()
    @Published private(set) var busy = false
    @Published private(set) var syncing = false
    @Published private(set) var guideStatus = ""
    @Published var page: Page?
    @Published var menu = false
    @Published var fullscreen = false
    @Published var failure: String?
    private(set) var retrySelection: Selection?
    @Published var filter = SectionFilter.all
    @Published var query = ""
    let playback = Playback()
    let profiles: ProfileClient
    private let provider: Provider
    private let vault = Keychain()
    private var loadTask: Task<Void, Never>?
    private var guideTask: Task<Void, Never>?
    private var opened = false
    private var lastSync = Date.distantPast

    private let isolated: Bool

    init(profiles: ProfileClient = ProfileClient(), provider: Provider = Provider(), isolated: Bool = false) {
        self.profiles = profiles
        self.provider = provider
        #if DEBUG
        self.isolated = isolated || ProcessInfo.processInfo.arguments.contains("-offline-ui-test") ||
            ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        #else
        self.isolated = isolated
        #endif
    }

    var preferences: Preferences { library.preferences }
    var categories: [String] { Set(catalogue?.channels.map(\.category) ?? []).sorted() }
    var sample: Bool { library.selection == .sample }

    func open() {
        guard !opened else { return }
        do {
            if !isolated { library = try vault.read() }
            opened = true
            if let selected = library.selection { select(selected) }
        } catch { failure = ServiceError.storage.localizedDescription }
    }

    func save(_ change: (inout Library) -> Void) throws {
        guard opened else { throw ServiceError.storage }
        var draft = library
        change(&draft)
        if !isolated { try vault.write(draft) }
        library = draft
    }

    func link(_ grant: LinkedProfile) throws {
        try save { $0.store(grant) }
        select(.profile(grant.id), approved: grant)
    }

    func select(_ choice: Selection, service: Service? = nil, approved: LinkedProfile? = nil) {
        guard !syncing else { return }
        page = nil
        menu = false
        reset()
        busy = true
        loadTask = Task {
            defer { if !Task.isCancelled { busy = false } }
            do {
                try Task.checkCancellation()
                // A failed viewer switch must never resume the previous person's service.
                if library.selection != nil { try save { $0.selection = nil } }
                let loaded: Catalogue
                switch choice {
                case .sample:
                    guard let file = Bundle.main.url(forResource: "Sample", withExtension: "mp4")
                    else { throw ServiceError.missingSample }
                    loaded = .sample(file: file)
                case .local:
                    guard let source = service ?? library.service else { throw ServiceError.noService }
                    loaded = try await provider.load(source)
                case .profile(let id):
                    guard let grant = library.profiles.first(where: { $0.id == id }) else { throw ProfileError.revoked }
                    let fresh: LinkedProfile
                    if let approved, approved.id == id { fresh = approved }
                    else { fresh = try await profiles.sync(grant) }
                    try Task.checkCancellation()
                    try save { $0.store(fresh) }
                    lastSync = Date()
                    loaded = try await provider.load(Service(source: fresh.source))
                }
                try Task.checkCancellation()
                try save {
                    if let service, choice == .local {
                        if $0.service != service { $0.local = Preferences() }
                        $0.service = service
                    }
                    $0.selection = choice
                }
                catalogue = loaded
                refreshGuide()
            } catch {
                guard !Task.isCancelled else { return }
                if error as? ProfileError == .revoked {
                    try? save { $0.remove(choice) }
                } else if service == nil {
                    retrySelection = choice
                }
                failure = message(error)
            }
        }
    }

    func reset() {
        loadTask?.cancel()
        guideTask?.cancel()
        busy = false
        fullscreen = false
        playback.stop()
        history = []
        catalogue = nil
        filter = .all
        query = ""
        guideStatus = ""
        failure = nil
        retrySelection = nil
    }

    func refreshGuide() {
        guideTask?.cancel()
        guard let url = catalogue?.guideURL else {
            guideStatus = sample ? "Offline sample listings" : "No XMLTV address supplied"
            return
        }
        guideStatus = "Loading listings…"
        guideTask = Task {
            do {
                let guide = try await provider.listings(url)
                try Task.checkCancellation()
                catalogue?.guide = guide
                guideStatus = "Updated at " + Date().formatted(date: .omitted, time: .shortened)
            } catch {
                if !Task.isCancelled { guideStatus = "Listings unavailable. You can still watch channels." }
            }
        }
    }

    func watch(_ channel: Channel, expand: Bool = false) {
        if playback.channel != channel {
            playback.play(channel)
            history.removeAll { $0.id == channel.id }
            history.insert(channel, at: 0)
            history = Array(history.prefix(13))
            fullscreen = expand || !preferences.preview
        } else { fullscreen = true }
    }

    func toggle(_ channel: Channel) {
        var next = preferences
        if !next.favourites.insert(channel.familyID).inserted { next.favourites.remove(channel.familyID) }
        Task {
            do { try await update(next) }
            catch { failure = message(error) }
        }
    }

    /// Synchronise only explicit edits. A pull is also used after returning to the app.
    func update(_ next: Preferences? = nil) async throws {
        guard !syncing, !busy, catalogue != nil else { return }
        let original = preferences
        if let viewer = library.viewer {
            syncing = true
            defer { syncing = false }
            let edits = next ?? original
            let changes = ProfileChanges(hidden: edits.hidden != original.hidden ? edits.hidden : nil,
                preview: edits.preview != original.preview ? edits.preview : nil,
                accent: edits.accent != original.accent ? edits.accent : nil)
            let fresh: LinkedProfile
            do {
                fresh = try await profiles.sync(viewer,
                    favourites: edits.favourites != original.favourites ? edits.favourites : nil, settings: changes)
            } catch ProfileError.revoked {
                reset()
                page = nil
                menu = false
                try save { $0.remove(.profile(viewer.id)) }
                throw ProfileError.revoked
            }
            try save { $0.store(fresh) }
            lastSync = Date()
            if viewer.sourceID != fresh.sourceID || viewer.sourceVersion != fresh.sourceVersion || fresh.source == nil {
                syncing = false
                select(.profile(fresh.id), approved: fresh)
                return
            }
        } else if let next {
            try save { if $0.selection == .sample { $0.sample = next } else { $0.local = next } }
        }
        if case .category(let group) = filter, preferences.hidden.contains(group) { filter = .all }
        if let channel = playback.channel, preferences.hidden.contains(channel.category) {
            fullscreen = false
            playback.stop()
        }
        history.removeAll { preferences.hidden.contains($0.category) }
    }

    func refreshProfileIfNeeded() async {
        guard library.viewer != nil, page == nil, !menu,
              Date().timeIntervalSince(lastSync) >= 180 else { return }
        do { try await update() }
        catch {
            if !Task.isCancelled {
                lastSync = Date()
                failure = message(error)
            }
        }
    }

    func remove(_ choice: Selection, locallyOnly: Bool = false) async throws {
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }
        if case .profile(let id) = choice, !locallyOnly,
           let grant = library.profiles.first(where: { $0.id == id }) {
            do { try await profiles.unlink(grant) }
            catch ProfileError.revoked { /* Already unlinked by the household. */ }
        }
        if library.selection == choice { reset() }
        try save { $0.remove(choice) }
    }

    func message(_ error: Error) -> String {
        // URLSession and media errors can include a credential-bearing URL.
        switch error {
        case let issue as ProfileError: return issue.localizedDescription
        case let issue as ServiceError: return issue.localizedDescription
        case let issue as Playlist.Failure: return issue.localizedDescription
        default: return ServiceError.connection.localizedDescription
        }
    }
}
