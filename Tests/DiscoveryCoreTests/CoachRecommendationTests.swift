import Testing
@testable import NexusDiscoveryCore

@Suite @MainActor
struct CoachRecommendationTests {
    @Test func privateGameRanksPublishedListingsWithStableTiesAndSearch() {
        let coaches = [
            FirebaseBookingService.Coach(id: "my-id", name: "Me", game: "VALORANT"),
            .init(id: "z", name: "Beta", game: "Rocket League"),
            .init(id: "b", name: "Zen", game: "VALORANT"),
            .init(id: "a", name: "Zen", game: "VALORANT")
        ]
        var preferences = SquadPreferences(personalized: true, favouriteGame: "VALORANT")
        #expect(preferences.coaches(coaches, viewer: "my-id").map(\.id) == ["a", "b", "z"])
        #expect(preferences.coaches(coaches, viewer: "my-id", search: " rocket ").map(\.id) == ["z"])
        preferences.personalized = false
        #expect(preferences.coaches(coaches, viewer: "my-id").map(\.id) == ["z", "a", "b"])
        #expect(preferences.matching.match(game: "VALORANT").reasons.isEmpty)
    }
}
