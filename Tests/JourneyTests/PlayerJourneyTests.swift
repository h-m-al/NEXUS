import Foundation
import Testing
@testable import NexusCommunityCore
@testable import NexusDiscoveryCore

@MainActor
struct PlayerJourneyTests {
    @Test func savedProfileDrivesBothDestinationsAfterSessionRestore() throws {
        let key = "NEXUS-Journey-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        defer {
            defaults.removePersistentDomain(forName: key)
            try? FileManager.default.removeItem(at: directory)
        }

        let service = LocalDemoSessionService(defaults: defaults)
        let session = DemoSessionViewModel(service: service)
        #expect(session.enter(mode: .login, email: "pilot@example.com", password: "sample123",
                              confirmation: "", selectedRole: .player))
        let persona = try #require(session.role?.rawValue)
        let repo = LocalCommunityRepository(personaID: persona, directory: directory)
        let community = CommunityViewModel(personaID: persona, repository: repo)
        let reactions = LocalHighlightInteractionStore(defaults: defaults)
        let feed = HighlightFeedViewModel(personaID: persona, store: reactions)
        feed.load()
        #expect(feed.visible(favouriteGames: community.favouriteGameNames, savedOnly: false).first?.game == "Rocket League")

        var edit = community.profile
        edit.favouriteGames = [.apex]
        edit.rank = .bronze
        edit.preferredLanguage = .french
        edit.playStyle = .casual
        try community.saveProfile(edit)
        let match = try #require(community.visibleLobbies.first)
        #expect(match.lobby.game == .apex)
        #expect(match.score == 8)
        try community.setJoined(true, lobbyID: match.id)
        let story = try #require(feed.visible(favouriteGames: community.favouriteGameNames, savedOnly: false).first)
        #expect(story.game == "Apex Legends")
        feed.toggle(.save, id: story.id)

        let restored = DemoSessionViewModel(service: service)
        let restoredID = try #require(restored.role?.rawValue)
        let restoredCommunity = CommunityViewModel(personaID: restoredID,
            repository: LocalCommunityRepository(personaID: restoredID, directory: directory))
        let restoredFeed = HighlightFeedViewModel(personaID: restoredID, store: reactions)
        restoredFeed.load()
        #expect(restoredCommunity.profile == edit)
        #expect(restoredCommunity.snapshot.joinedIDs == [match.id])
        #expect(restoredFeed.visible(favouriteGames: restoredCommunity.favouriteGameNames, savedOnly: true) == [story])
        restored.signOut()
        #expect(DemoSessionViewModel(service: service).role == nil)
    }
}
