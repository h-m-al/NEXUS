import Foundation
import Testing
@testable import NexusCommunityCore

@Suite @MainActor
struct IndependentAuditCommunity {
    @Test func invalidDirectSaveCannotReplaceValidCommunityArchive() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NEXUS-Audit-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repo = LocalCommunityRepository(personaID: "player", directory: directory)
        let valid = CommunitySnapshot(personaID: "player")
        try repo.save(valid)
        let url = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        let before = try Data(contentsOf: url)
        var invalid = valid
        invalid.profile.username = "?"
        #expect(throws: (any Error).self) { try repo.save(invalid) }
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func invalidProfileThroughViewModelPreservesExistingData() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NEXUS-Audit-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repo = LocalCommunityRepository(personaID: "player", directory: directory)
        let vm = CommunityViewModel(personaID: "player", repository: repo)
        let original = vm.profile
        try vm.saveProfile(original)
        var invalid = original
        invalid.favouriteGames = []
        #expect(throws: CommunityError.self) { try vm.saveProfile(invalid) }
        #expect(vm.profile == original)
        #expect(try repo.load().profile == original)
    }

    @Test func finalAvailableSeatCanBeJoinedLeftAndRejoined() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NEXUS-Audit-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repo = LocalCommunityRepository(personaID: "player", directory: directory)
        let vm = CommunityViewModel(personaID: "player", repository: repo)
        let lobby = try #require(GameLobby.samples.first { $0.capacity - $0.occupants == 1 })
        try vm.setJoined(true, lobbyID: lobby.id)
        #expect(vm.snapshot.joinedIDs.contains(lobby.id))
        #expect(throws: CommunityError.self) { try vm.setJoined(true, lobbyID: lobby.id) }
        try vm.setJoined(false, lobbyID: lobby.id)
        #expect(!vm.snapshot.joinedIDs.contains(lobby.id))
        try vm.setJoined(true, lobbyID: lobby.id)
        #expect(try repo.load().joinedIDs.contains(lobby.id))
    }
}
