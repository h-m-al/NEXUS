import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import EmulatorTestSupport
@testable import NexusDiscoveryCore

@Suite @MainActor
struct ConnectedHighlightJourneyTests {
    @Test func privateReactionsAndPreferenceUseExistingRankingWithoutInventingLikeCounts() {
        let clips = LocalHighlightRepository.catalog
        let mine = HighlightInteractions(liked: ["apex-ring"], saved: ["ow-peel"])
        let fav = SquadPreferences(personalized: true, favouriteGame: "VALORANT")
        #expect(RankedHighlight.feed(clips, interactions: mine, preferences: fav.matching, savedOnly: false).first?.id == "val-retake")
        #expect(RankedHighlight.feed(clips, interactions: mine, preferences: fav.matching, savedOnly: true).map(\.id) == ["ow-peel"])
        let off = SquadPreferences(personalized: false, favouriteGame: "VALORANT")
        #expect(RankedHighlight.feed(clips, interactions: mine, preferences: off.matching, savedOnly: false).map(\.id) == clips.map(\.id))
    }

    @Test func signedOutAndUnknownClipsCannotWrite() async {
        let client = FirebaseIdentityService { _ in Issue.record("Unexpected request"); return (Data(), 500) }
        let service = FirebaseHighlightReactions(account: client)
        await #expect(throws: IdentityIssue.signInAgain) { try await service.set(.like, to: true, clipID: "apex-ring") }
        await #expect(throws: CaseServiceIssue.self) { try await service.set(.save, to: true, clipID: "unknown") }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func emulatorKeepsReactionsPrivateAndDeliversTheSelectedClipReportToAReviewer() async throws {
        let email = "clip-\(UUID().uuidString)@example.test"
        let password = UUID().uuidString
        let player = FirebaseIdentityService(configuration: .emulator)
        let owner = try await player.register(email: email, password: password)
        let prefs = FirebasePrivatePreferences(account: player)
        let base = try await prefs.load()
        _ = try await prefs.save(SquadPreferences(personalized: true, favouriteGame: "Overwatch 2"), basedOn: base)
        let reactions = FirebaseHighlightReactions(account: player)
        let feed = RankedHighlight.feed(LocalHighlightRepository.catalog, interactions: try await reactions.load(),
                                        preferences: try await prefs.load().squad.matching, savedOnly: false)
        let clip = try #require(feed.first?.entry)
        #expect(clip.id == "ow-peel")
        try await reactions.set(.like, to: true, clipID: clip.id)
        try await reactions.set(.save, to: true, clipID: clip.id)
        try await reactions.set(.save, to: true, clipID: clip.id)
        let receipt = UUID()
        let reports = FirebaseCaseService(account: player)
        try await reports.submitReport(id: receipt, subject: clip.id, reason: "Review this clip", evidence: "Please review the end of the clip.")
        let submitted = try await reports.record(.reports, id: receipt.uuidString)
        #expect(submitted.subject == clip.id && submitted.status == "pending" && submitted.reportedUID == nil)
        player.signOut()

        let fresh = FirebaseIdentityService(configuration: .emulator)
        _ = try await fresh.signIn(email: email, password: password)
        let bookmarks = FirebaseHighlightReactions(account: fresh)
        #expect(try await bookmarks.load() == HighlightInteractions(liked: [clip.id], saved: [clip.id]))
        try await bookmarks.set(.like, to: false, clipID: clip.id)
        #expect(try await bookmarks.load() == HighlightInteractions(liked: [], saved: [clip.id]))

        let reviewer = FirebaseIdentityService(configuration: .emulator)
        let moderatorEmail = "review-\(UUID().uuidString)@example.test"
        let reviewerID = try await reviewer.register(email: moderatorEmail, password: password)
        #expect(try await FirebaseHighlightReactions(account: reviewer).load() == HighlightInteractions())
        let ownerClips = reviewer.configuration.firestoreURL.appendingPathComponent("privateHighlightReactions")
            .appendingPathComponent(owner.userID).appendingPathComponent("clips")
        #expect(try await reviewer.authorized(URLRequest(url: ownerClips)).1 == 403)

        // The reserved emulator owner only provisions a disposable reviewer. The screen's Swift client records the decision.
        let fixtureURL = URL(string: "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/projects/demo-nexus/accounts:update")!
        var fixture = URLRequest(url: fixtureURL)
        fixture.httpMethod = "POST"
        fixture.setValue("Bearer owner", forHTTPHeaderField: "Authorization")
        fixture.setValue("application/json", forHTTPHeaderField: "Content-Type")
        fixture.httpBody = try JSONSerialization.data(withJSONObject: ["localId": reviewerID.userID, "customAttributes": #"{"moderator":true}"#])
        let (_, response) = try await URLSession.shared.data(for: fixture)
        try #require((response as? HTTPURLResponse)?.statusCode == 200)
        reviewer.signOut()
        let actual = try await reviewer.signIn(email: moderatorEmail, password: password)
        try #require(actual.isReviewer)
        let review = FirebaseCaseService(account: reviewer)
        let item = try await review.record(.reports, id: receipt.uuidString)
        let outcome = try await review.review(item, decision: "dismissed", note: "Checked the selected catalog highlight.")
        #expect(outcome == "dismissed")
        let final = try await FirebaseCaseService(account: fresh).record(.reports, id: receipt.uuidString)
        #expect(final.status == "dismissed" && final.subject == clip.id && final.reviewerUID == actual.userID)
        #expect(outcome == final.status && final.id == item.id)
        try await bookmarks.set(.save, to: false, clipID: clip.id)
        #expect(try await bookmarks.load() == HighlightInteractions())
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func emulatorRecoversLostSaveReplyAndRejectsUncommittedChange() async throws {
        var writes = 0
        var confirmReads = 0
        let account = FirebaseIdentityService(configuration: .emulator) { request in
            guard let url = request.url, url.host == "127.0.0.1", [9099, 8080].contains(url.port ?? 0) else {
                throw URLError(.unsupportedURL)
            }
            if request.httpMethod == "PATCH" {
                writes += 1
                if writes == 2 { throw URLError(.notConnectedToInternet) }
            } else if url.path.hasSuffix("/clips/rl-backboard") { confirmReads += 1 }
            let (bytes, response) = try await URLSession.shared.data(for: request)
            let code = try #require((response as? HTTPURLResponse)?.statusCode)
            if request.httpMethod == "PATCH" && code == 200 { throw URLError(.networkConnectionLost) }
            return (bytes, code)
        }
        _ = try await account.register(email: "retry-\(UUID().uuidString)@example.test", password: "local-retry-123")
        let store = FirebaseHighlightReactions(account: account)
        try await store.set(.save, to: true, clipID: "rl-backboard")
        #expect(writes == 1 && confirmReads == 1)
        #expect(try await store.load().saved == ["rl-backboard"])
        await #expect(throws: IdentityIssue.unavailable) {
            try await store.set(.save, to: false, clipID: "rl-backboard")
        }
        #expect(writes == 2 && confirmReads == 2)
        #expect(try await store.load().saved == ["rl-backboard"])
        account.signOut()
    }
}
