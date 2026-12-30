import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif
#if canImport(SwiftUI)
import Observation
#endif

nonisolated struct TeammateSuggestion: Identifiable {
    let id: String
    let profile: GamerProfile
    let score: Int
    let reasons: [String]
}

nonisolated struct RecommendedLounge: Identifiable {
    let room: LoungeRoom
    let match: NexusMatch
    var id: String { room.id }
}

#if canImport(SwiftUI)
@Observable
#endif
@MainActor
final class CommunityViewModel {
    let personaID: String
    private let repository: any CommunityRepository
    private(set) var snapshot: CommunitySnapshot
    private(set) var directory = LocalSquadDirectory()
    private(set) var hasLoaded = false
    private(set) var loadError: String?
    var filters = LobbyFilters()

    init(personaID: String, repository: (any CommunityRepository)? = nil, loadImmediately: Bool = true) {
        self.personaID = personaID
        self.repository = repository ?? LocalCommunityRepository(personaID: personaID)
        snapshot = CommunitySnapshot(personaID: personaID)
        if loadImmediately { refresh() }
    }

    var profile: GamerProfile { snapshot.profile }
    var favouriteGameNames: [String] { profile.favouriteGames.map(\.rawValue).sorted() }
    var preferences: NexusPreferences {
        NexusPreferences(enabled: hasLoaded, games: favouriteGameNames, rank: profile.rank.rawValue,
                         language: profile.preferredLanguage.rawValue, style: profile.playStyle.rawValue)
    }
    var visibleLobbies: [LobbyMatch] { rankedLobbies(using: preferences) }

    func rankedLobbies(using preferences: NexusPreferences) -> [LobbyMatch] {
        guard hasLoaded else { return [] }
        return directory.lobbies.filter { filters.matches($0, joinedIDs: snapshot.joinedIDs) }
            .map { LobbyMatch($0, preferences: preferences) }
            .sorted { lhs, rhs in lhs.score == rhs.score ? lhs.id < rhs.id : lhs.score > rhs.score }
    }

    func teammates(using preferences: NexusPreferences, discoverable: (String) -> Bool) -> [TeammateSuggestion] {
        guard hasLoaded else { return [] }
        return ["player", "coach"].filter { $0 != personaID && discoverable($0) }.map { peer in
            let profile = directory.snapshot(for: peer).profile
            let games = profile.favouriteGames.map(\.rawValue).sorted()
            let best = games.map {
                preferences.match(game: $0, language: profile.preferredLanguage.rawValue,
                                  rank: profile.rank.rawValue, style: profile.playStyle.rawValue)
            }.max { $0.score < $1.score }
            return TeammateSuggestion(id: peer, profile: profile, score: best?.score ?? 0, reasons: best?.reasons ?? [])
        }.sorted { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }
    }

    func readDirectory() throws -> LocalSquadDirectory {
        if let shared = repository as? any SquadDirectoryRepository {
            return try shared.directoryState()
        }
        var local = LocalSquadDirectory()
        local.personas[personaID] = try repository.load()
        return local
    }

    private func reload() throws {
        do {
            let latest = try readDirectory()
            directory = latest
            snapshot = latest.snapshot(for: personaID)
            hasLoaded = true
            loadError = nil
        } catch {
            hasLoaded = false
            loadError = error.localizedDescription
            throw error
        }
    }

    func refresh() { try? reload() }

    func saveProfile(_ draft: GamerProfile, editing base: GamerProfile? = nil) throws {
        let original = base ?? profile
        try SharingSafety.check(draft.biography)
        let valid = try draft.validated()
        try reload()
        var next = snapshot
        next.profile = try valid.merging(changesFrom: original, into: next.profile)
        try commit(next)
    }

    func occupiedSeats(in lobby: GameLobby) -> Int {
        lobby.occupants + directory.members(of: lobby.id).count
    }

    func setJoined(_ joined: Bool, lobbyID: String) throws {
        try reload()
        guard let lobby = directory.lobbies.first(where: { $0.id == lobbyID }) else { throw CommunityError.unknownLobby }
        var next = snapshot
        if joined {
            guard !next.joinedIDs.contains(lobbyID) else { throw CommunityError.alreadyJoined }
            guard occupiedSeats(in: lobby) < lobby.capacity else { throw CommunityError.lobbyFull }
            next.joinedIDs.insert(lobbyID)
        } else {
            guard next.joinedIDs.remove(lobbyID) != nil else { throw CommunityError.notJoined }
        }
        try commit(next)
        if !joined { LocalLoungeService.shared.revokeMembership(persona: personaID, squadID: lobbyID) }
    }

    func waitlist(for lobbyID: String) -> [SquadWaitlistEntry] {
        directory.waitlist(for: lobbyID)
    }

    func waitlistPosition(for lobbyID: String) -> Int? {
        directory.waitlistPosition(of: personaID, in: lobbyID)
    }

    @discardableResult
    func joinWaitlist(lobbyID: String, at date: Date = Date()) throws -> Int {
        guard let shared = repository as? any SquadDirectoryRepository else {
            throw CommunityError.waitlistUnavailable
        }
        try reload()
        let position = try shared.joinWaitlist(lobbyID: lobbyID, at: date)
        try reload()
        return position
    }

    func leaveWaitlist(lobbyID: String) throws {
        guard let shared = repository as? any SquadDirectoryRepository else {
            throw CommunityError.waitlistUnavailable
        }
        try reload()
        try shared.leaveWaitlist(lobbyID: lobbyID)
        try reload()
    }

    private func commit(_ next: CommunitySnapshot) throws {
        try repository.save(next)
        if let shared = repository as? any SquadDirectoryRepository {
            let latest = try shared.directoryState()
            directory = latest
            snapshot = latest.snapshot(for: personaID)
        } else {
            snapshot = next
            directory.personas[personaID] = next
        }
    }

    @discardableResult
    func createSquad(_ draft: SquadDraft) throws -> GameLobby {
        guard let shared = repository as? any SquadDirectoryRepository else { throw CommunityError.creationUnavailable }
        let lobby = try shared.create(draft)
        refresh()
        filters = LobbyFilters()
        return lobby
    }

    func createRoom(_ room: LoungeRoom) throws {
        guard let shared = repository as? any SquadDirectoryRepository else { throw LoungeError.unavailable }
        try shared.createRoom(room)
        refresh()
    }

    func availableRooms(using preferences: NexusPreferences) -> [RecommendedLounge] {
        guard hasLoaded else { return [] }
        return directory.rooms.filter { $0.permits(persona: personaID, state: directory) }.map { room in
            RecommendedLounge(room: room, match: preferences.match(game: room.game.rawValue,
                language: room.language.rawValue, rank: nil, style: nil))
        }.sorted { lhs, rhs in
            if lhs.match.score == rhs.match.score { return lhs.room.id < rhs.room.id }
            return lhs.match.score > rhs.match.score
        }
    }
}
