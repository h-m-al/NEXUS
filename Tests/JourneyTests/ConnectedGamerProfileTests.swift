import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import NexusDiscoveryCore

@Suite @MainActor
struct ConnectedGamerProfileTests {
    @Test func rejectsInvalidPlayerIDsAndHandlesBeforeNetworkAccess() async throws {
        let account = FirebaseIdentityService { request in
            if request.url?.lastPathComponent == "accounts:signInWithPassword" {
                return (Data(#"{"localId":"owner","idToken":"demo-token"}"#.utf8), 200)
            }
            Issue.record("Unexpected request")
            return (Data(), 500)
        }
        let cards = FirebaseGamerCards(account: account)
        await #expect(throws: CaseServiceIssue.self) { try await cards.read("../unknown") }
        _ = try await account.signIn(email: "profile@example.test", password: "demo-pwd")
        let prefs = PrivatePreferencesRecord(uid: "owner", version: nil)
        await #expect(throws: CaseServiceIssue.self) {
            try await cards.save(GamerCard(handle: "x"), share: false, previous: nil, preferences: prefs)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"))
    func privateProfileCanBeSharedContactedAndHiddenAgainAfterRelogin() async throws {
        let player = FirebaseIdentityService(configuration: .emulator), visitor = FirebaseIdentityService(configuration: .emulator)
        let email = "profile-\(UUID())@example.test", password = UUID().uuidString
        let owner = try await player.register(email: email, password: password)
        let peer = try await visitor.register(email: "peer-\(UUID())@example.test", password: UUID().uuidString)
        let cards = FirebaseGamerCards(account: player), other = FirebaseGamerCards(account: visitor)
        let prefs = FirebasePrivatePreferences(account: player)
        let original = try await prefs.load()
        let input = GamerCard(handle: "DunePlayer", bio: "Back-post rotations.", rank: "Gold", language: "Arabic", style: "Competitive")
        try await cards.save(input, share: false, previous: nil, preferences: original)
        await #expect(throws: CaseServiceIssue.self) { try await other.read(owner.userID) }
        let first = try #require(try await cards.read(owner.userID))
        #expect(first.card == input)
        let settings = try await prefs.load()
        let fav = try await prefs.save(SquadPreferences(personalized: true, favouriteGame: "Rocket League"), basedOn: settings)
        try await cards.save(input, share: true, previous: first, preferences: fav)
        #expect(try await other.read(owner.userID)?.card == input)
        #expect(try await prefs.load().squad.favouriteGame == "Rocket League")
        let sender = FirebaseDirectMessages(account: visitor, viewer: peer.userID)
        let receiver = FirebaseDirectMessages(account: player, viewer: owner.userID)
        try await sender.openInbox(); try await receiver.openInbox()
        let message = UUID()
        try await sender.send(id: message, to: owner.userID, body: "Practice together?")
        #expect(try await receiver.page().contains { $0.id == message.uuidString })
        player.signOut()
        _ = try await player.signIn(email: email, password: password)
        let reread = try #require(try await cards.read(owner.userID))
        #expect(reread.card.handle == "DunePlayer")
        var edit = input; edit.bio = "Training for doubles."
        try await cards.save(edit, share: false, previous: reread, preferences: try await prefs.load())
        await #expect(throws: CaseServiceIssue.self) { try await other.read(owner.userID) }
        await #expect(throws: CaseServiceIssue.self) {
            try await cards.save(input, share: true, previous: first, preferences: fav)
        }
        let url = player.configuration.firestoreURL.appendingPathComponent("gamerProfiles").appendingPathComponent(owner.userID)
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        let forged = ["handle": "WrongOwner", "bio": edit.bio, "rank": edit.rank, "language": edit.language, "style": edit.style]
        request.httpBody = try JSONSerialization.data(withJSONObject: ["fields": forged.mapValues { ["stringValue": $0] }])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        #expect(try await visitor.authorized(request).1 == 403)
    }
}
