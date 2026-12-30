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
        NexusFiles.demoKey("nexus.demo.highlights.v1." + personaID)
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
        retryChange = nil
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

    private(set) var retryChange: HighlightChange?

    func toggle(_ action: HighlightAction, id: String) {
        let current = action == .like ? interactions.liked : interactions.saved
        apply(HighlightChange(id: id, action: action, selected: !current.contains(id)))
    }

    func retry() {
        if let retryChange { apply(retryChange) }
    }

    private func apply(_ change: HighlightChange) {
        let id = change.id
        guard loaded, highlights.contains(where: { $0.id == id }) else { return }
        do {
            // Read before changing a single ID so another window's edits survive.
            var updated = try store.load(personaID: personaID)
            updated.set(change.action, to: change.selected, clipID: id)
            try store.save(updated, personaID: personaID)
            retryChange = nil
            interactions = updated
            message = nil
            NotificationCenter.default.post(name: .nexusHighlightAffinityChanged, object: personaID)
        } catch {
            retryChange = change
            message = "This change wasn’t saved. Try again."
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

// Personalization chooses the initial order. Changes to affinity must not move the
// card under a finger. Always use fresh contents and drop unavailable IDs.
nonisolated struct HighlightOrder {
    private(set) var ids: [String] = []

    mutating func reconcile(_ ranked: [RankedHighlight]) {
        let available = Set(ranked.map(\.id))
        ids.removeAll { !available.contains($0) }
        var known = Set(ids)
        for clip in ranked where known.insert(clip.id).inserted { ids.append(clip.id) }
    }

    func items(_ ranked: [RankedHighlight]) -> [RankedHighlight] {
        var fresh = Dictionary(ranked.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        return (ids + ranked.map(\.id)).compactMap { fresh.removeValue(forKey: $0) }
    }
}

nonisolated struct HighlightChange: Equatable {
    let id: String
    let action: HighlightAction
    let selected: Bool
}

// An account owns one writer. A late read cannot undo a completed PATCH. A
// failed write retains its exact target value, including an ambiguous timeout.
nonisolated struct HighlightUpdates {
    struct Request: Equatable {
        let token = UUID()
        let change: HighlightChange
    }

    private(set) var revision = UUID()
    private(set) var reactions = HighlightInteractions()
    private(set) var pending: Request?
    private(set) var failed: HighlightChange?

    mutating func beginRead() -> UUID? {
        guard pending == nil else { return nil }
        revision = UUID()
        return revision
    }

    @discardableResult
    mutating func accept(_ value: HighlightInteractions, revision token: UUID) -> Bool {
        guard token == revision, pending == nil else { return false }
        reactions = value
        if let failed {
            let ids = failed.action == .save ? value.saved : value.liked
            if ids.contains(failed.id) == failed.selected { self.failed = nil }
        }
        return true
    }

    mutating func begin(_ change: HighlightChange) -> Request? {
        guard pending == nil else { return nil }
        let ids = change.action == .save ? reactions.saved : reactions.liked
        guard ids.contains(change.id) != change.selected else { return nil }
        revision = UUID()
        let request = Request(change: change)
        pending = request
        return request
    }

    @discardableResult
    mutating func complete(_ request: Request, success: Bool) -> Bool {
        guard request == pending else { return false }
        let change = request.change
        pending = nil
        if success {
            reactions.set(change.action, to: change.selected, clipID: change.id)
            if failed == change { failed = nil }
        } else { failed = change }
        return true
    }
}

nonisolated struct ClipPlayback {
    private(set) var selection: String?
    mutating func play(_ id: String) { selection = id }
    // Visibility callbacks may arrive after a different clip has started.
    mutating func stop(_ id: String? = nil) {
        if id == nil || id == selection { selection = nil }
    }
    mutating func retain(available: Set<String>) {
        if let selection, !available.contains(selection) { stop() }
    }
}
