import Foundation

struct Preferences: Codable, Equatable, Sendable {
    var favourites = Set<String>()
    var hidden = Set<String>()
    var preview = true
    var accent = "Mint"
}

enum Selection: Codable, Equatable, Sendable {
    case local, profile(String), sample
}

struct Library: Codable, Sendable {
    var installation = UUID().uuidString.lowercased()
    var profiles: [LinkedProfile] = []
    var service: Service?
    var selection: Selection?
    var local = Preferences()
    var sample = Preferences()

    var viewer: LinkedProfile? {
        guard case .profile(let id) = selection else { return nil }
        return profiles.first { $0.id == id }
    }

    var preferences: Preferences {
        if let viewer {
            return Preferences(favourites: viewer.favourites, hidden: viewer.hidden, preview: viewer.preview, accent: viewer.accent)
        }
        return selection == .sample ? sample : local
    }

    mutating func store(_ profile: LinkedProfile) {
        profiles.removeAll { $0.id == profile.id }
        profiles.append(profile.grantOnly)
    }

    mutating func remove(_ item: Selection) {
        if selection == item { selection = nil }
        switch item {
        case .sample: sample = Preferences()
        case .local: service = nil; local = Preferences()
        case .profile(let id): profiles.removeAll { $0.id == id }
        }
    }
}

enum SectionFilter: Hashable {
    case all, favourites, recent, sports, category(String)

    var title: String {
        switch self {
        case .all: return "All channels"
        case .favourites: return "Favourites"
        case .recent: return "Recent"
        case .sports: return "Sports"
        case .category(let title): return title
        }
    }

    func channels(in catalogue: Catalogue, preferences: Preferences, history: [Channel],
                  query: String, now: Date) -> [Channel] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = self == .recent ? history : catalogue.channels
        return source.filter { channel in
            guard !preferences.hidden.contains(channel.category) else { return false }
            switch self {
            case .favourites where !preferences.favourites.contains(channel.familyID): return false
            case .category(let name) where name != channel.category: return false
            case .sports:
                let combined = channel.category + " " + channel.name
                guard ["sport", "football", "racing", "tennis", "golf", "cricket"].contains(where: {
                    combined.localizedCaseInsensitiveContains($0)
                }) else { return false }
            default: break
            }
            if term.isEmpty || channel.name.localizedStandardContains(term) ||
                channel.category.localizedStandardContains(term) { return true }
            return catalogue.guide.schedule(for: channel, at: now).contains { $0.title.localizedStandardContains(term) }
        }
    }
}

extension Guide {
    func current(_ channel: Channel, at now: Date) -> Programme? {
        schedule(for: channel, at: now).first { $0.start <= now }
    }
}
