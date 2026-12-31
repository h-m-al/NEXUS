import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import EmulatorTestSupport
@testable import NexusDiscoveryCore

@Suite @MainActor struct ConnectedPermanentBanTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func confirmedBanStopsOldTokensAndNewLoginsWhileOtherAccountsCanStillUseNexus() async throws {
        let (reporter, _, _) = try await ModerationLoopback.registration()
        let (target, email, password) = try await ModerationLoopback.registration()
        let (moderator, _, _) = try await ModerationLoopback.registration(moderator: true)
        let (peer, _, _) = try await ModerationLoopback.registration()
        let uid = try #require(target.identity?.userID), reportID = UUID()
        let squad = "squad-" + UUID().uuidString.lowercased()
        let listing = ConnectedSquadListing(id: squad, ownerUID: uid, title: "Tournament practice", goal: "Practice rotations",
                                           game: "VALORANT", rank: "Gold", language: "English", style: "Competitive", capacity: 2)
        try await FirebaseSquadDirectory(account: target).create(listing)
        _ = try await FirebaseSquadMembership(account: reporter).join(squad)
        _ = try await FirebaseSquadMembership(account: peer).wait(squad)
        let prefs = FirebasePrivatePreferences(account: target)
        _ = try await prefs.save(SquadPreferences(personalized: false), basedOn: try await prefs.load())
        let room = "ban-test-" + UUID().uuidString
        try await FirebaseLoungeService(account: target).setJoined(true, room: room)
        let token = try await credentials(email: email, password: password)
        let firestore = target.configuration.firestoreURL.appendingPathComponent("privatePreferences").appendingPathComponent(uid)
        let rtdb = target.configuration.databaseOrigin.appendingPathComponent("loungePresence/" + room + "/" + uid + ".json")
            .appending(queryItems: [URLQueryItem(name: "ns", value: "demo-nexus-default-rtdb"), URLQueryItem(name: "auth", value: token.idToken)])
        #expect(try await status(firestore, token: token.idToken) == 200)
        #expect(try await status(rtdb) == 200)
        let cases = FirebaseCaseService(account: reporter), review = FirebaseCaseService(account: moderator)
        try await cases.submitReport(id: reportID, subject: "account-case", reason: "Repeated abuse", evidence: "Confirmed incidents", reportedUID: uid)
        let item = try await review.record(.reports, id: reportID.uuidString)
        await #expect(throws: CaseServiceIssue.denied) { try await cases.review(item, decision: "banned", note: "Not a reviewer") }
        let explanation = "Confirmed repeated abuse."
        let context = "Matched separate incident references in the staff review."
        await #expect(throws: CaseServiceIssue.invalidInput("Write a separate staff note that differs from the explanation.")) {
            _ = try await review.review(item, decision: "banned", note: explanation, staffContext: explanation)
        }
        #expect(try await review.record(.reports, id: reportID.uuidString) == item)
        #expect(try await review.review(item, decision: "banned", note: explanation, staffContext: context) == "banRequested")
        let receipt = try await ModerationLoopback.settled(cases, id: reportID, pending: "banRequested")
        try #require(receipt.status == "banned" && receipt.banAppliedAt != nil, "Start the local account ban worker.")
        #expect(receipt.reviewNote == explanation)
        #expect(try await review.staffContext(for: receipt) == context)
        await #expect(throws: CaseServiceIssue.denied) { _ = try await cases.staffContext(for: receipt) }
        let promoted = try await FirebaseSquadMembership(account: peer).roster(squad)
        #expect(promoted.joined && promoted.count == 2)
        let temporaryID = UUID()
        try await cases.submitReport(id: temporaryID, subject: "separate-case", reason: "Abuse", evidence: "Separate issue", reportedUID: uid)
        let next = try await review.record(.reports, id: temporaryID.uuidString)
        _ = try await review.review(next, decision: "accountSuspended", note: "Independent request.",
                                    staffContext: "Reviewed an independent incident in the follow-up case.")
        #expect(try await ModerationLoopback.settled(cases, id: temporaryID, pending: "accountSuspensionRequested").status == "accountSuspensionUnavailable")
        #expect(try await status(firestore, token: token.idToken) == 403)
        #expect([401, 403].contains(try await status(rtdb)))
        #expect([401, 403].contains(try await status(rtdb, method: "PUT", body: Data("true".utf8))))
        await #expect(throws: IdentityIssue.accountDisabled) {
            try await ModerationLoopback.client().signIn(email: email, password: password)
        }
        let refresh = target.configuration.identityURL(method: "", refresh: true)
        #expect(try await status(refresh, method: "POST", body: Data(("grant_type=refresh_token&refresh_token=" + token.refreshToken).utf8),
                                 contentType: "application/x-www-form-urlencoded") == 400)
        let other = FirebaseLoungeService(account: peer)
        #expect(try await other.membership(room: room).count == 0)
        try await other.setJoined(true, room: room)
        #expect(try await other.membership(room: room).joined)
        #expect(try await FirebasePrivatePreferences(account: peer).load().uid == peer.identity?.userID)
        try await other.setJoined(false, room: room)
    }

    private struct Tokens: Decodable { let idToken: String; let refreshToken: String }

    private func credentials(email: String, password: String) async throws -> Tokens {
        let url = FirebaseConfiguration.emulator.identityURL(method: "signInWithPassword")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["email": email, "password": password, "returnSecureToken": true])
        return try JSONDecoder().decode(Tokens.self, from: await ModerationLoopback.isolatedRequest(request).0)
    }

    private func status(_ url: URL, token: String? = nil, method: String = "GET", body: Data? = nil,
                        contentType: String = "application/json") async throws -> Int {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (_, response) = try await ModerationLoopback.isolatedRequest(request)
        return response
    }
}
