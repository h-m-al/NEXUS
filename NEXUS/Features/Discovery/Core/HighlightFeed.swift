import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif
#if canImport(SwiftUI)
import Observation
#endif

nonisolated struct GamingHighlight: Identifiable, Equatable {
    let id: String
    let game: String
    let creator: String
    let title: String
    let summary: String
    let breakdown: String
    let symbol: String
    let sampleLikes: Int

    func matchesFavourite(_ games: [String]) -> Bool {
        games.contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(game) == .orderedSame
        }
    }
}

@MainActor
protocol HighlightRepository {
    func fetchHighlights() throws -> [GamingHighlight]
}

@MainActor
struct LocalHighlightRepository: HighlightRepository {
    func fetchHighlights() throws -> [GamingHighlight] { Self.catalog }

    static let catalog: [GamingHighlight] = [
        GamingHighlight(
            id: "rl-backboard", game: "Rocket League", creator: "OrbitLine",
            title: "The second touch", summary: "A teammate reads the backboard while the keeper follows the ball.",
            breakdown: "OrbitLine sends a high pass against the backboard. The keeper jumps early, leaving the rebound for a late runner. Watch the timing of the second car when you recreate the play.",
            symbol: "soccerball", sampleLikes: 48
        ),
        GamingHighlight(
            id: "val-retake", game: "VALORANT", creator: "Saffron IGL",
            title: "Five seconds of patience", summary: "Two defenders wait for each other before retaking a site.",
            breakdown: "The first defender holds cover until the second arrives. A flash clears the close corner and the pair cross together. The decisive move is the pause before they commit.",
            symbol: "scope", sampleLikes: 63
        ),
        GamingHighlight(
            id: "ow-peel", game: "Overwatch 2", creator: "PulseRelay",
            title: "A save behind the point", summary: "A tank turns back to protect a support just as the team regroups.",
            breakdown: "PulseRelay spots a flanker on the support and briefly gives up space on the objective. Both players survive, then return through cover with the rest of their team.",
            symbol: "shield.lefthalf.filled", sampleLikes: 37
        ),
        GamingHighlight(
            id: "apex-ring", game: "Apex Legends", creator: "DuneScout",
            title: "The quiet rotation", summary: "A squad takes the long route to reach the final ring with cover.",
            breakdown: "DuneScout marks a ridge and rotates before the ring closes. By trading an early fight for better positioning, all three teammates reach the final circle together.",
            symbol: "mountain.2.fill", sampleLikes: 54
        )
    ]
}

nonisolated struct HighlightInteractions: Codable, Equatable {
    var liked: Set<String> = []
    var saved: Set<String> = []

    mutating func set(_ action: HighlightAction, to selected: Bool, clipID: String) {
        let field: WritableKeyPath<Self, Set<String>> = action == .like ? \.liked : \.saved
        if selected { self[keyPath: field].insert(clipID) }
        else { self[keyPath: field].remove(clipID) }
    }
}

nonisolated enum HighlightAction {
    case like, save
}

@MainActor
protocol HighlightInteractionStore {
    func load(personaID: String) throws -> HighlightInteractions
    func save(_ value: HighlightInteractions, personaID: String) throws
}

nonisolated private enum HighlightStorageError: Error {
    case unreadableReactions
}

@MainActor
struct LocalHighlightInteractionStore: HighlightInteractionStore {
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func key(_ personaID: String) -> String {
        "nexus.demo.highlights.v1." + personaID
    }

    func load(personaID: String) throws -> HighlightInteractions {
        guard let raw = defaults.object(forKey: key(personaID)) else {
            return HighlightInteractions()
        }
        guard let data = raw as? Data else { throw HighlightStorageError.unreadableReactions }
        do {
            return try JSONDecoder().decode(HighlightInteractions.self, from: data)
        } catch is DecodingError {
            throw HighlightStorageError.unreadableReactions
        }
    }

    func save(_ value: HighlightInteractions, personaID: String) throws {
        defaults.set(try JSONEncoder().encode(value), forKey: key(personaID))
    }
}

#if canImport(SwiftUI)
@Observable
#endif
@MainActor
final class HighlightFeedViewModel {
    private let personaID: String
    private let repository: any HighlightRepository
    private let store: any HighlightInteractionStore
    private(set) var highlights: [GamingHighlight] = []
    private(set) var interactions = HighlightInteractions()
    private(set) var loaded = false
    private(set) var needsReactionReset = false
    private(set) var message: String?

    init(
        personaID: String, repository: (any HighlightRepository)? = nil,
        store: (any HighlightInteractionStore)? = nil
    ) {
        self.personaID = personaID
        self.repository = repository ?? LocalHighlightRepository()
        self.store = store ?? LocalHighlightInteractionStore()
    }

    func load() {
        needsReactionReset = false
        do {
            let entries = try repository.fetchHighlights()
            let saved = try store.load(personaID: personaID)
            highlights = entries
            interactions = saved
            loaded = true
            message = nil
        } catch HighlightStorageError.unreadableReactions {
            loaded = false
            needsReactionReset = true
            message = "This role’s saved likes and bookmarks are unreadable. You can retry or reset them."
        } catch {
            loaded = false
            message = "Your local highlights could not be loaded. Try again."
        }
    }

    func resetUnreadableReactions() {
        guard needsReactionReset else { return }
        do {
            // A second window may already have repaired the data.
            do {
                _ = try store.load(personaID: personaID)
            } catch HighlightStorageError.unreadableReactions {
                try store.save(HighlightInteractions(), personaID: personaID)
            }
            load()
            NotificationCenter.default.post(name: .nexusHighlightAffinityChanged, object: personaID)
        } catch {
            message = "The saved reactions could not be reset. Try again."
        }
    }

    func visible(favouriteGames: [String], savedOnly: Bool) -> [GamingHighlight] {
        let entries = highlights.filter { !savedOnly || interactions.saved.contains($0.id) }
        // Keep editorial order within each group for stable, explainable results.
        return entries.filter { $0.matchesFavourite(favouriteGames) }
            + entries.filter { !$0.matchesFavourite(favouriteGames) }
    }

    func toggle(_ action: HighlightAction, id: String) {
        guard loaded, highlights.contains(where: { $0.id == id }) else { return }
        do {
            // Read before changing a single ID so another window's edits survive.
            var updated = try store.load(personaID: personaID)
            switch action {
            case .like:
                if !updated.liked.insert(id).inserted { updated.liked.remove(id) }
            case .save:
                if !updated.saved.insert(id).inserted { updated.saved.remove(id) }
            }
            try store.save(updated, personaID: personaID)
            interactions = updated
            message = nil
            NotificationCenter.default.post(name: .nexusHighlightAffinityChanged, object: personaID)
        } catch {
            message = "Your change could not be saved. Reload the feed and try again."
        }
    }
}

extension Notification.Name {
    static let nexusHighlightAffinityChanged = Notification.Name("NEXUS.highlightAffinityChanged")
}

@MainActor
enum LocalHighlightAffinity {
    static func games(personaID: String) throws -> [String] {
        let reactions = try LocalHighlightInteractionStore().load(personaID: personaID)
        let ids = reactions.liked.union(reactions.saved)
        let entries = try LocalHighlightRepository().fetchHighlights()
        return Array(Set(entries.filter { ids.contains($0.id) }.map(\.game))).sorted()
    }
}

nonisolated struct RankedHighlight: Identifiable {
    let entry: GamingHighlight
    let match: NexusMatch
    var id: String { entry.id }
}

extension HighlightFeedViewModel {
    func ranked(preferences: NexusPreferences, savedOnly: Bool) -> [RankedHighlight] {
        RankedHighlight.feed(highlights, interactions: interactions, preferences: preferences, savedOnly: savedOnly)
    }
}

extension RankedHighlight {
    static func feed(_ highlights: [GamingHighlight], interactions: HighlightInteractions,
                     preferences: NexusPreferences, savedOnly: Bool) -> [Self] {
        let ids = interactions.liked.union(interactions.saved)
        let signals = Array(Set(highlights.filter { ids.contains($0.id) }.map(\.game)))
        let policy = NexusPreferences(enabled: preferences.enabled, games: preferences.games, rank: preferences.rank,
                                      language: preferences.language, style: preferences.style, affinityGames: signals)
        let results = highlights.enumerated().compactMap { index, entry -> (Int, GamingHighlight, NexusMatch)? in
            guard !savedOnly || interactions.saved.contains(entry.id) else { return nil }
            return (index, entry, policy.match(game: entry.game))
        }
        return results.sorted { a, b in
            a.2.score == b.2.score ? a.0 < b.0 : a.2.score > b.2.score
        }.map { RankedHighlight(entry: $0.1, match: $0.2) }
    }
}
