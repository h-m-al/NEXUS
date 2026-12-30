import Foundation
import Testing
@testable import NexusCommunityCore

@MainActor
private final class MemoryCommunityRepository: CommunityRepository {
    var state = CommunitySnapshot(personaID: "player")
    var failSave = false
    enum Failure: Error { case write }

    func load() -> CommunitySnapshot { state }
    func save(_ snapshot: CommunitySnapshot) throws {
        if failSave { throw Failure.write }
        state = snapshot
    }
}

@MainActor
struct CommunityTests {
    @Test func membershipPreservedWhenFilteredAndRestored() throws {
        let model = makeModel()

        // 1. Join a lobby
        try model.setJoined(true, lobbyID: "rl-rotations")
        #expect(model.snapshot.joinedIDs.contains("rl-rotations"))

        // 2. Apply a filter that hides it
        model.filters.search = "Random text to hide everything"
        #expect(!model.visibleLobbies.map(\.id).contains("rl-rotations"))

        // 3. Clear the filter so it reappears
        model.filters = LobbyFilters()

        // 4. Verify membership is still active
        #expect(model.visibleLobbies.map(\.id).contains("rl-rotations"))
        #expect(model.snapshot.joinedIDs.contains("rl-rotations"))
    }

    @Test func failingProfileSavePreservesDisplayedAndStoredProfile() {
        let repository = MemoryCommunityRepository()
        let model = CommunityViewModel(personaID: "player", repository: repository)
        let original = model.profile
        var draft = original
        draft.username = "Hasan"
        draft.rank = .bronze
        draft.preferredLanguage = .arabic
        draft.playStyle = .casual
        draft.favouriteGames = [.apex]

        repository.failSave = true
        #expect(throws: MemoryCommunityRepository.Failure.write) { try model.saveProfile(draft) }
        #expect(model.profile == original)
        #expect(repository.state.profile == original)
    }

    @Test func invalidBioOrEmptyGamesKeepFullSavedProfileUnchanged() {
        let repository = MemoryCommunityRepository()
        let model = CommunityViewModel(personaID: "player", repository: repository)
        let original = model.profile

        var longBioDraft = original
        longBioDraft.username = "Hasan"
        longBioDraft.rank = .bronze
        longBioDraft.biography = String(repeating: "a", count: 181)
        #expect(throws: CommunityError.longBiography) { try model.saveProfile(longBioDraft) }
        #expect(model.profile == original)
        #expect(repository.state.profile == original)

        var emptyGamesDraft = original
        emptyGamesDraft.username = "Hasan"
        emptyGamesDraft.preferredLanguage = .arabic
        emptyGamesDraft.favouriteGames = []
        #expect(throws: CommunityError.noFavouriteGame) { try model.saveProfile(emptyGamesDraft) }
        #expect(model.profile == original)
        #expect(repository.state.profile == original)
    }

    private func makeModel() -> CommunityViewModel {
        CommunityViewModel(personaID: "player", repository: MemoryCommunityRepository())
    }

    @Test func trimsProfileTextAndAcceptsBoundaryLengths() throws {
        let model = makeModel()
        var draft = model.profile
        draft.username = "  Pilot_7 "
        draft.biography = "  \(String(repeating: "a", count: 180))  "
        try model.saveProfile(draft)
        #expect(model.profile.username == "Pilot_7")
        #expect(model.profile.biography.count == 180)
        draft.username = String(repeating: "A", count: 20)
        draft.biography = ""
        try model.saveProfile(draft)
        #expect(model.profile.biography.isEmpty)
    }

    @Test func rejectsInvalidHandlesWithoutChangingIdentity() {
        let model = makeModel()
        var draft = model.profile
        for input in ["", "  ", "ab", "a b", "a/b", String(repeating: "X", count: 21), "🚀🚀🚀"] {
            draft.username = input
            #expect(throws: CommunityError.invalidUsername) { try model.saveProfile(draft) }
        }
        #expect(model.profile.username == "DunePilot")
    }

    @Test func validatesBiographyAndFavouriteGames() {
        let model = makeModel()
        var draft = model.profile
        draft.biography = String(repeating: "a", count: 181)
        #expect(throws: CommunityError.longBiography) { try model.saveProfile(draft) }
        draft.biography = "Practice"
        draft.favouriteGames = []
        #expect(throws: CommunityError.noFavouriteGame) { try model.saveProfile(draft) }
    }

    @Test func explainsEveryPointAndReordersAfterEditingPreferences() throws {
        let model = makeModel()
        let first = try #require(model.visibleLobbies.first)
        #expect(first.id == "rl-rotations")
        #expect(first.score == 8)
        #expect(first.reasons == ["Favourite game", "English language", "Gold rank", "Competitive play"])
        var updated = model.profile
        updated.favouriteGames = [.apex]
        updated.rank = .bronze
        updated.preferredLanguage = .french
        updated.playStyle = .casual
        try model.saveProfile(updated)
        #expect(model.visibleLobbies.first?.id == "apex-route")
        #expect(model.visibleLobbies.first?.score == 8)
        #expect(model.favouriteGameNames == ["Apex Legends"])
    }

    @Test func tiesUseStableLobbyIdentifiers() throws {
        let model = makeModel()
        var draft = model.profile
        draft.rank = .bronze
        draft.preferredLanguage = .french
        try model.saveProfile(draft)
        let ordered = model.visibleLobbies
        let groups = Dictionary(grouping: ordered, by: \.score)
        #expect(groups.values.contains { $0.count > 1 })
        for group in groups.values {
            #expect(group.map(\.id) == group.map(\.id).sorted())
        }
    }

    @Test func combinesGameRankLanguageAndSearch() {
        let model = makeModel()
        model.filters = LobbyFilters(search: "  bAHrAIn ", game: .rocketLeague, rank: .gold,
                                     language: .arabic)
        #expect(model.visibleLobbies.map(\.id) == ["rl-doubles"])
        model.filters.language = .english
        #expect(model.visibleLobbies.isEmpty)
        model.filters = LobbyFilters()
        #expect(model.visibleLobbies.count == GameLobby.samples.count)
    }

    @Test func rejectsFullUnknownAndDuplicateMemberships() throws {
        let model = makeModel()
        #expect(throws: CommunityError.lobbyFull) { try model.setJoined(true, lobbyID: "val-scrim") }
        #expect(throws: CommunityError.unknownLobby) { try model.setJoined(true, lobbyID: "missing") }
        try model.setJoined(true, lobbyID: "rl-rotations")
        #expect(throws: CommunityError.alreadyJoined) { try model.setJoined(true, lobbyID: "rl-rotations") }
        model.filters.joinedOnly = true
        #expect(model.visibleLobbies.map(\.id) == ["rl-rotations"])
        try model.setJoined(false, lobbyID: "rl-rotations")
        #expect(model.visibleLobbies.isEmpty)
        #expect(throws: CommunityError.notJoined) { try model.setJoined(false, lobbyID: "rl-rotations") }
    }

    @Test func failingSaveKeepsDisplayedAndStoredState() {
        let repository = MemoryCommunityRepository()
        let model = CommunityViewModel(personaID: "player", repository: repository)
        repository.failSave = true
        #expect(throws: MemoryCommunityRepository.Failure.write) { try model.setJoined(true, lobbyID: "rl-doubles") }
        #expect(model.snapshot.joinedIDs.isEmpty)
        #expect(repository.state.joinedIDs.isEmpty)
    }

    @Test func diskRoundTripKeepsPersonasIsolated() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        func model(_ persona: String) -> CommunityViewModel {
            CommunityViewModel(personaID: persona, repository: LocalCommunityRepository(personaID: persona, directory: directory))
        }
        let player = model("player")
        #expect(player.loadError == nil)
        var draft = player.profile
        draft.username = "CloudWing"
        try player.saveProfile(draft)
        try player.setJoined(true, lobbyID: "ow-dive")
        #expect(model("player").snapshot == player.snapshot)
        #expect(model("coach").profile.username == "OrbitCoach")
        #expect(model("coach").snapshot.joinedIDs.isEmpty)
    }

    @Test func staleScenesPreserveUnrelatedWrites() throws {
        let shared = MemoryCommunityRepository()
        let first = CommunityViewModel(personaID: "player", repository: shared)
        let second = CommunityViewModel(personaID: "player", repository: shared)
        var updated = first.profile
        updated.username = "HarbourPilot"
        try first.saveProfile(updated)
        try second.setJoined(true, lobbyID: "rl-doubles")
        #expect(shared.state.profile.username == "HarbourPilot")
        first.refresh()
        #expect(first.snapshot.joinedIDs == ["rl-doubles"])
    }

    @Test func corruptArchiveIsPreservedAndCanBeRetried() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repo = LocalCommunityRepository(personaID: "player", directory: directory)
        let model = CommunityViewModel(personaID: "player", repository: repo)
        try model.setJoined(true, lobbyID: "rl-doubles")
        let url = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        let original = try Data(contentsOf: url)
        let corrupt = Data("broken JSON".utf8)
        try corrupt.write(to: url)
        model.refresh()
        #expect(model.loadError != nil)
        #expect(throws: CommunityError.invalidArchive) { try model.setJoined(false, lobbyID: "rl-doubles") }
        #expect(try Data(contentsOf: url) == corrupt)
        try original.write(to: url)
        model.refresh()
        #expect(model.loadError == nil)
        #expect(model.snapshot.joinedIDs == ["rl-doubles"])
    }
}
