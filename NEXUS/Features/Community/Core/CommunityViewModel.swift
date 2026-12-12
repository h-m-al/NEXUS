import Foundation
#if canImport(SwiftUI)
import Observation
#endif

#if canImport(SwiftUI)
@Observable
#endif
@MainActor
final class CommunityViewModel {
    private let repository: any CommunityRepository
    private(set) var snapshot: CommunitySnapshot
    private(set) var loadError: String?
    var filters = LobbyFilters()

    init(personaID: String, repository: (any CommunityRepository)? = nil) {
        self.repository = repository ?? LocalCommunityRepository(personaID: personaID)
        snapshot = CommunitySnapshot(personaID: personaID)
        refresh()
    }

    var profile: GamerProfile { snapshot.profile }
    var favouriteGameNames: [String] { profile.favouriteGames.map(\.rawValue).sorted() }

    var visibleLobbies: [LobbyMatch] {
        GameLobby.samples.filter { filters.matches($0, joinedIDs: snapshot.joinedIDs) }
            .map { LobbyMatch($0, profile: profile) }
            .sorted { lhs, rhs in
                if lhs.score == rhs.score { return lhs.id < rhs.id }
                return lhs.score > rhs.score
            }
    }

    func refresh() {
        do {
            snapshot = try repository.load()
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    func saveProfile(_ draft: GamerProfile) throws {
        let valid = try draft.validated()
        try update { $0.profile = valid }
    }

    func setJoined(_ joined: Bool, lobbyID: String) throws {
        guard let lobby = GameLobby.samples.first(where: { $0.id == lobbyID }) else {
            throw CommunityError.unknownLobby
        }
        try update { state in
            if joined {
                guard !state.joinedIDs.contains(lobbyID) else { throw CommunityError.alreadyJoined }
                guard lobby.occupants < lobby.capacity else { throw CommunityError.lobbyFull }
                state.joinedIDs.insert(lobbyID)
            } else {
                guard state.joinedIDs.remove(lobbyID) != nil else { throw CommunityError.notJoined }
            }
        }
    }

    private func update(_ change: (inout CommunitySnapshot) throws -> Void) throws {
        // Multiple scenes can use the same persona. Re-read on the main actor so an edit
        // in one scene preserves other scenes' changes to memberships or the profile.
        var latest: CommunitySnapshot
        do {
            latest = try repository.load()
        } catch {
            loadError = error.localizedDescription
            throw error
        }
        snapshot = latest
        loadError = nil
        try change(&latest)
        try repository.save(latest)
        snapshot = latest
    }
}
