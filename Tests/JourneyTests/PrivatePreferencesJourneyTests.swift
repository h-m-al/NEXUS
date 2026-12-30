import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import EmulatorTestSupport
@testable import NexusCommunityCore
@testable import NexusDiscoveryCore

@Suite @MainActor
struct PrivatePreferencesJourneyTests {
    @Test func preferenceDetourRetainsUnsavedGameAndItsRevisionUntilExplicitReload() {
        var edit = SquadPreferenceEditor()
        let original = PrivatePreferencesRecord(uid: "one", version: "first")
        edit.receive(original, owner: "one")
        edit.draft.favouriteGame = "Overwatch 2"
        #expect(edit.changed && edit.saved == original)
        let latest = PrivatePreferencesRecord(uid: "one", version: "other-device",
                                              squad: .init(personalized: false, favouriteGame: "VALORANT"))
        edit.receive(latest, owner: "one")
        #expect(edit.saved == original)
        #expect(edit.draft.favouriteGame == "Overwatch 2")
        let foreign = PrivatePreferencesRecord(uid: "two", version: "another-account")
        edit.receive(foreign, owner: "one", replacing: true)
        edit.receive(foreign, owner: "two", replacing: true)
        #expect(edit.saved == original && edit.changed)
        edit.receive(latest, owner: "one", replacing: true)
        #expect(edit.draft == latest.squad && edit.saved == latest && !edit.changed)
        #expect(SquadPreferenceEditor().saved == nil)
    }

    @Test func savedGameAndOptOutChangeTheCatalogAndRoomDestination() throws {
        let enabled = SquadPreferences(personalized: true, favouriteGame: "Overwatch 2")
        let first = try #require(LobbyMatch.catalog(using: enabled.matching).first)
        #expect(first.lobby.game == .overwatch)
        #expect(first.reasons == ["Favourite game"])
        #expect(LoungeRoom.squad(first.lobby).id == "voice-ow-dive")

        let disabled = SquadPreferences(personalized: false, favouriteGame: "Overwatch 2")
        let ordinary = LobbyMatch.catalog(using: disabled.matching)
        #expect(ordinary.map(\.id) == GameLobby.samples.map(\.id))
        #expect(ordinary.allSatisfy { $0.reasons.isEmpty })
    }

    @Test func retriesACommittedSaveWithALostReplyAndKeepsLegacyPrivacyFlags() async throws {
        let legacy: [String: Any] = ["personalized": ["booleanValue": true], "discoverable": ["booleanValue": false],
                                     "acceptsMessages": ["booleanValue": false]]
        var fields = legacy
        var patches = 0
        let account = FirebaseIdentityService { request in
            if request.url?.lastPathComponent == "accounts:signInWithPassword" {
                return (Data(#"{"localId":"owner","idToken":"fake"}"#.utf8), 200)
            }
            if request.url?.path.hasSuffix("documents:commit") == true {
                patches += 1
                let body = try JSONSerialization.jsonObject(with: try #require(request.httpBody)) as? [String: Any]
                let writes = try #require(body?["writes"] as? [[String: Any]])
                #expect(writes.first?["currentDocument"] as? [String: String] == ["updateTime": "version0"])
                let update = try #require(writes.first?["update"] as? [String: Any])
                #expect((update["name"] as? String)?.hasSuffix("/privatePreferences/owner") == true)
                fields = try #require(update["fields"] as? [String: Any])
                throw URLError(.networkConnectionLost)
            }
            #expect(request.url?.path.hasSuffix("/privatePreferences/owner") == true)
            return (try JSONSerialization.data(withJSONObject: ["updateTime": "version\(patches)", "fields": fields]), 200)
        }
        _ = try await account.signIn(email: "owner@example.test", password: "unused-token")
        let service = FirebasePrivatePreferences(account: account)
        let old = try await service.load()
        #expect(old.squad.favouriteGame == nil)
        let desired = SquadPreferences(personalized: true, favouriteGame: "VALORANT")
        await #expect(throws: IdentityIssue.unavailable) { try await service.save(desired, basedOn: old) }
        let retried = try await service.save(desired, basedOn: old)
        #expect(retried.squad == desired)
        #expect(!retried.discoverable && !retried.acceptsMessages)
        #expect(patches == 1)
        await #expect(throws: CaseServiceIssue.self) {
            try await service.save(SquadPreferences(personalized: false), basedOn: old)
        }
        #expect(patches == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func privateProfileEditsChangeSquadOrderAndReasonsAndOptOutRestoresTheCatalog() async throws {
        let account = FirebaseIdentityService(configuration: .emulator)
        let owner = try await account.register(email: UUID().uuidString + "@example.test", password: UUID().uuidString)
        let settings = FirebasePrivatePreferences(account: account), cards = FirebaseGamerCards(account: account)
        let defaults = try await settings.load()
        #expect(try await settings.squadProfile(for: defaults) == nil)
        var card = GamerCard(handle: "RankedPlayer", bio: "", rank: "Platinum", language: "Arabic", style: "Competitive")
        try await cards.save(card, share: false, previous: nil, preferences: defaults)
        func matches() async throws -> [LobbyMatch] {
            let saved = try await settings.load()
            let profile = try await settings.squadProfile(for: saved)
            return LobbyMatch.catalog(using: saved.squad.matching(profile: profile))
        }
        let first = try #require(try await matches().first)
        #expect(first.id == "val-retakes")
        #expect(first.reasons == ["Arabic language","Platinum rank","Competitive play"])
        card.rank = "Bronze"; card.language = "French"; card.style = "Casual"
        try await cards.save(card, share: false, previous: try await cards.read(owner.userID),
                             preferences: try await settings.load())
        #expect(try await matches().first?.id == "apex-route")
        _ = try await settings.save(SquadPreferences(personalized: false), basedOn: try await settings.load())
        let plain = try await matches()
        #expect(plain.map(\.id) == GameLobby.samples.map(\.id))
        #expect(plain.allSatisfy { $0.reasons.isEmpty })
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func emulatorRestoresRecommendationsAndIsolatesTwoSignedInPlayers() async throws {
        let email = "prefs-\(UUID().uuidString)@example.test"
        let secret = UUID().uuidString
        let firstClient = FirebaseIdentityService(configuration: .emulator)
        let owner = try await firstClient.register(email: email, password: secret)
        let service = FirebasePrivatePreferences(account: firstClient)
        let empty = try await service.load()
        #expect(empty.version == nil)
        let selected = SquadPreferences(personalized: true, favouriteGame: "Apex Legends")
        let saved = try await service.save(selected, basedOn: empty)
        #expect(try await service.save(selected, basedOn: empty) == saved)
        firstClient.signOut()

        let fresh = FirebaseIdentityService(configuration: .emulator)
        #expect(try await fresh.signIn(email: email, password: secret) == owner)
        let freshService = FirebasePrivatePreferences(account: fresh)
        let restored = try await freshService.load()
        #expect(restored == saved)
        let room = try #require(LobbyMatch.catalog(using: restored.squad.matching).first)
        #expect(room.lobby.game == .apex)
        let roomID = LoungeRoom.squad(room.lobby).id
        let presence = FirebaseLoungeService(account: fresh)
        let squad = FirebaseSquadMembership(account: fresh)
        await #expect(throws: CaseServiceIssue.invalidInput("Join this squad before opening its lounge.")) {
            try await presence.setJoined(true, room: roomID)
        }
        _ = try await squad.join(room.lobby.id)
        try await presence.setJoined(true, room: roomID)
        #expect(try await presence.membership(room: roomID).joined)
        try await presence.setJoined(false, room: roomID)
        #expect(try await !presence.membership(room: roomID).joined)
        _ = try await squad.leave(room.lobby.id, lounge: roomID)

        let noSuggestions = SquadPreferences(personalized: false, favouriteGame: selected.favouriteGame)
        let optedOut = try await freshService.save(noSuggestions, basedOn: restored)
        #expect(LobbyMatch.catalog(using: optedOut.squad.matching).map(\.id) == GameLobby.samples.map(\.id))
        let noGame = try await freshService.save(SquadPreferences(), basedOn: optedOut)
        #expect(noGame.squad.favouriteGame == nil)

        _ = try await fresh.register(email: "peer-\(UUID().uuidString)@example.test", password: secret)
        #expect(try await freshService.load().version == nil)
        await #expect(throws: IdentityIssue.signInAgain) {
            try await freshService.save(selected, basedOn: restored)
        }
        let ownerURL = fresh.configuration.firestoreURL.appendingPathComponent("privatePreferences").appendingPathComponent(owner.userID)
        #expect(try await fresh.authorized(URLRequest(url: ownerURL)).1 == 403)
    }
}
