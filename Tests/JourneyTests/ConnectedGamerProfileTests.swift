import Foundation
import Testing
import EmulatorTestSupport
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import NexusDiscoveryCore

@Suite @MainActor
struct ConnectedGamerProfileTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func lostProfileAcknowledgementVerifiesBothSharingAndContentWithoutLeakingThePrivateGame() async throws {
        var lose = false
        let owner = FirebaseIdentityService(configuration: .emulator) { request in
            let (bytes, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 500
            if lose, request.url?.absoluteString.hasSuffix(":commit") == true, status == 200 {
                lose = false
                throw URLError(.networkConnectionLost)
            }
            return (bytes, status)
        }
        let visitor = FirebaseIdentityService(configuration: .emulator)
        let uid = try await owner.register(email: UUID().uuidString + "@example.test", password: UUID().uuidString).userID
        _ = try await visitor.register(email: UUID().uuidString + "@example.test", password: UUID().uuidString)
        let cards = FirebaseGamerCards(account: owner), publicCards = FirebaseGamerCards(account: visitor)
        let privateData = FirebasePrivatePreferences(account: owner)
        let previous = try await privateData.load()
        let prefs = try await privateData.save(SquadPreferences(personalized: true, favouriteGame: "Rocket League"), basedOn: previous)
        let publicCard = GamerCard(handle: "Practice", featuredGame: "VALORANT")
        for bad in [GamerCard(handle: "Practice", rank: "Master"),
                    GamerCard(handle: "Practice", language: "Unknown"),
                    GamerCard(handle: "Practice", style: "Other")] {
            do {
                try await cards.save(bad, share: true, previous: nil, preferences: prefs)
                Issue.record("Unsupported player attributes must not be saved")
            } catch CaseServiceIssue.invalidInput { }
        }
        #expect(try await cards.read(uid) == nil)
        lose = true
        try await cards.save(publicCard, share: true, previous: nil, preferences: prefs)
        #expect(!lose)
        #expect(try await publicCards.read(uid)?.card == publicCard)
        #expect(try await privateData.load().squad.favouriteGame == "Rocket League")
        let privateURL = owner.configuration.firestoreURL.appendingPathComponent("privatePreferences/" + uid)
        #expect(try await visitor.authorized(URLRequest(url: privateURL)).1 == 403)
        let restored = try #require(try await cards.read(uid))
        let refreshed = try await privateData.load()
        lose = true
        try await cards.save(publicCard, share: false, previous: restored, preferences: refreshed)
        #expect(!lose)
        await #expect(throws: CaseServiceIssue.self) { _ = try await publicCards.read(uid) }
        #expect(try await !privateData.load().discoverable)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func sharedPortraitFollowsProfilePrivacyAndCanBeRemovedAfterSignIn() async throws {
        let owner = FirebaseIdentityService(configuration: .emulator)
        var masked = false
        let guest = FirebaseIdentityService(configuration: .emulator) { request in
            guard let url = request.url, url.host == "127.0.0.1" else { throw URLError(.unsupportedURL) }
            let (body, reply) = try await URLSession.shared.data(for: request)
            let status = (reply as? HTTPURLResponse)?.statusCode ?? 500
            if status == 200, url.path.contains("/gamerProfiles/"), url.query != nil {
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                #expect(items == [URLQueryItem(name: "mask.fieldPaths", value: "handle")])
                let fields = (try JSONSerialization.jsonObject(with: body) as? [String:Any])?["fields"] as? [String:Any]
                #expect(fields?.count == 1 && fields?["handle"] != nil && fields?["avatar"] == nil)
                masked = true
            }
            return (body,status)
        }
        let email = "photo-\(UUID().uuidString)@example.test", password = "avatarUser-9214"
        let uid = try await owner.register(email: email, password: password).userID
        _ = try await guest.register(email: "guest-\(UUID().uuidString)@example.test", password: password)
        let cards = FirebaseGamerCards(account: owner), viewer = FirebaseGamerCards(account: guest)
        let prefs = FirebasePrivatePreferences(account: owner)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let photo = try Data(contentsOf: root.appendingPathComponent("NEXUS/Features/Discovery/Media/val-retake-poster.jpg"))
        var profile = GamerCard(handle: "ClipAuthor", avatarJPEG: photo)
        try await cards.save(profile, share: true, previous: nil, preferences: try await prefs.load())
        #expect(try await viewer.read(uid)?.card.avatarJPEG == photo)
        #expect(try await viewer.displayHandle(uid) == "ClipAuthor")
        #expect(masked)
        owner.signOut(); _ = try await owner.signIn(email: email, password: password)
        #expect(try await cards.read(uid)?.card.avatarJPEG == photo)
        try await cards.save(profile, share: false, previous: try await cards.read(uid), preferences: try await prefs.load())
        await #expect(throws: CaseServiceIssue.self) { _ = try await viewer.read(uid) }
        #expect(try await viewer.displayHandle(uid) == nil)
        profile.avatarJPEG = nil
        try await cards.save(profile, share: true, previous: try await cards.read(uid), preferences: try await prefs.load())
        #expect(try await viewer.read(uid)?.card.avatarJPEG == nil)
    }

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
        #expect(try await cards.displayHandle("../unknown") == nil)
        #expect(try await cards.displayHandle("closed-\(UUID())") == nil)
        _ = try await account.signIn(email: "profile@example.test", password: "demo-pwd")
        let prefs = PrivatePreferencesRecord(uid: "owner", version: nil)
        await #expect(throws: CaseServiceIssue.self) {
            try await cards.save(GamerCard(handle: "x"), share: false, previous: nil, preferences: prefs)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func aProfileDraftCanBeSavedAfterAnotherClientChangesUnrelatedPrivacyAndSquadPreferences() async throws {
        let email = "draft-\(UUID())@example.test", password = UUID().uuidString
        let editor = FirebaseIdentityService(configuration: .emulator)
        let id = try await editor.register(email: email, password: password)
        let settings = FirebasePrivatePreferences(account: editor)
        let cards = FirebaseGamerCards(account: editor)
        let input = GamerCard(handle: "GoldDune", bio: "Learning rotations.")
        try await cards.save(input, share: false, previous: nil, preferences: try await settings.load())
        let openedProfile = try #require(try await cards.read(id.userID))
        let openedPreferences = try await settings.load()

        let second = FirebaseIdentityService(configuration: .emulator)
        _ = try await second.signIn(email: email, password: password)
        let inbox = FirebaseDirectMessages(account: second, viewer: id.userID)
        try await inbox.setAcceptsMessages(false)
        let otherPreferences = FirebasePrivatePreferences(account: second)
        let choice = SquadPreferences(personalized: false, favouriteGame: "Apex Legends")
        _ = try await otherPreferences.save(choice, basedOn: try await otherPreferences.load())

        var edited = input
        edited.bio = "Practising together."
        try await cards.save(edited, share: false, previous: openedProfile, preferences: openedPreferences)
        #expect(try await cards.read(id.userID)?.card == edited)
        let final = try await settings.load()
        #expect(final.squad == choice && !final.discoverable && !final.acceptsMessages)

        let beforeSharing = try #require(try await cards.read(id.userID))
        try await FirebaseGamerCards(account: second).save(edited, share: true, previous: beforeSharing, preferences: final)
        await #expect(throws: CaseServiceIssue.self) {
            try await cards.save(edited, share: false, previous: beforeSharing, preferences: final)
        }
        #expect(try await settings.load().discoverable)
    }

    @Test func mailboxSetupFailureKeepsTheAuthenticatedSessionAndCanBeRetried() async throws {
        var writes = 0
        let account = FirebaseIdentityService { request in
            if request.url?.lastPathComponent == "accounts:signInWithPassword" {
                return (Data(#"{"localId":"player","idToken":"test"}"#.utf8), 200)
            }
            if request.url?.path.hasSuffix("documents:batchGet") == true {
                return (Data(#"[{"missing":"projects/demo-nexus/databases/(default)/documents/accountBans/player","readTime":"2026-01-01T00:00:00Z"}]"#.utf8), 200)
            }
            if request.url?.path.hasSuffix("documents:commit") == true {
                writes += 1
                return (Data(), writes == 1 ? 503 : 200)
            }
            Issue.record("Unexpected request")
            return (Data(), 500)
        }
        let workspace = FirebaseWorkspaceModel(account: account)
        await workspace.perform { try await workspace.enterAccount(email: "p@example.test", password: "unused-pw", registering: false) }?.value
        #expect(workspace.identity?.userID == "player" && workspace.notice?.contains("retry") == true)
        try await FirebaseDirectMessages(account: account, viewer: "player").openInbox()
        #expect(writes == 2)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func privateProfileCanBeSharedContactedAndHiddenAgainAfterRelogin() async throws {
        let player = FirebaseIdentityService(configuration: .emulator), visitor = FirebaseIdentityService(configuration: .emulator)
        let email = "profile-\(UUID())@example.test", password = UUID().uuidString
        let workspace = FirebaseWorkspaceModel(account: player)
        let otherWorkspace = FirebaseWorkspaceModel(account: visitor)
        #expect(try await workspace.enterAccount(email: email, password: password, registering: true) == nil)
        #expect(try await otherWorkspace.enterAccount(email: "peer-\(UUID())@example.test", password: UUID().uuidString, registering: true) == nil)
        let owner = try #require(player.identity)
        let peer = try #require(visitor.identity)
        let cards = FirebaseGamerCards(account: player), other = FirebaseGamerCards(account: visitor)
        let prefs = FirebasePrivatePreferences(account: player)
        let original = try await prefs.load()
        let input = GamerCard(handle: "DunePlayer", bio: "Back-post rotations.", rank: "Gold", language: "Arabic", style: "Competitive", featuredGame: "VALORANT")
        try await cards.save(input, share: false, previous: nil, preferences: original)
        await #expect(throws: CaseServiceIssue.self) { try await other.read(owner.userID) }
        let first = try #require(try await cards.read(owner.userID))
        #expect(first.card == input)
        let settings = try await prefs.load()
        let fav = try await prefs.save(SquadPreferences(personalized: true, favouriteGame: "Rocket League"), basedOn: settings)
        try await cards.save(input, share: true, previous: first, preferences: fav)
        #expect(try await other.read(owner.userID)?.card == input)
        #expect(try await other.read(owner.userID)?.card.featuredGame == "VALORANT")
        var invalidCard = input
        invalidCard.handle = "bad/name"
        await #expect(throws: CaseServiceIssue.self) { try await cards.save(invalidCard, share: true, previous: first, preferences: fav) }
        #expect(try await other.read(owner.userID)?.card == input)
        #expect(try await prefs.load().squad.favouriteGame == "Rocket League")
        let sender = FirebaseDirectMessages(account: visitor, viewer: peer.userID)
        let receiver = FirebaseDirectMessages(account: player, viewer: owner.userID)
        // Neither player has visited the Inbox tab. Normal account entry prepared both mailboxes.
        let message = UUID()
        try await sender.send(id: message, to: owner.userID, body: "Practice together?")
        #expect(try await receiver.page().contains { $0.id == message.uuidString })
        try await receiver.setAcceptsMessages(false)
        player.signOut()
        #expect(try await workspace.enterAccount(email: email, password: password, registering: false) == nil)
        #expect(try await !receiver.acceptsMessages())
        #expect(try await prefs.load().squad.favouriteGame == "Rocket League")
        await #expect(throws: CaseServiceIssue.denied) { try await sender.send(id: UUID(), to: owner.userID, body: "Opted out") }
        try await receiver.setAcceptsMessages(true)
        try await receiver.setBlocked(true, peer: peer.userID)
        #expect(try await workspace.enterAccount(email: email, password: password, registering: false) == nil)
        await #expect(throws: CaseServiceIssue.denied) { try await sender.send(id: UUID(), to: owner.userID, body: "Blocked") }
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
