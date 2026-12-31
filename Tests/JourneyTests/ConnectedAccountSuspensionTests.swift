import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import EmulatorTestSupport
@testable import NexusDiscoveryCore

@Suite @MainActor struct ConnectedAccountSuspensionTests {
    @Test func trustedActionsRequireASeparatePrivateNoteWithoutChangingOtherDecisions() {
        let explanation = "Confirmed repeated incidents."
        for action in ["approved", "accountSuspended", "banned"] {
            for invalid in ["", "  \n ", "!!!", explanation, "confirmed REPEATED incidents!", String(repeating: "x", count: 501)] {
                #expect(ReviewStaffNote.issue(for: action, explanation: explanation, context: invalid) != nil)
            }
            #expect(ReviewStaffNote.issue(for: action, explanation: explanation, context: "راجعت الأدلة") == nil)
            #expect(ReviewStaffNote.issue(for: action, explanation: explanation, context: String(repeating: "x", count: 500)) == nil)
        }
        for action in ["rejected", "warned", "suspended", "actioned", "removed", "dismissed"] {
            #expect(ReviewStaffNote.issue(for: action, explanation: explanation, context: "") == nil)
        }
    }

    @Test func disabledCurrentSessionLeavesTheWorkspaceWithAnAccountNotice() async throws {
        var restricted = false
        let account = FirebaseIdentityService { request in
            if request.url?.path.hasSuffix("accounts:signInWithPassword") == true {
                return (Data(#"{"localId":"owner","idToken":"current","refreshToken":"refresh"}"#.utf8), 200)
            }
            if request.url?.path.hasSuffix("documents:batchGet") == true {
                if restricted { return (Data(), 403) }
                return (Data(#"[{"missing":"projects/demo-nexus/databases/(default)/documents/accountBans/owner","readTime":"2026-01-01T00:00:00Z"}]"#.utf8), 200)
            }
            if request.url?.path.hasSuffix("/v1/token") == true {
                return (Data(#"{"error":{"message":"USER_DISABLED"}}"#.utf8), 400)
            }
            return (Data(), 200)
        }
        let model = FirebaseWorkspaceModel(account: account)
        await model.perform { try await model.enterAccount(email: "owner@example.test", password: "unused-pw", registering: false) }?.value
        #expect(model.access == .available)
        restricted = true
        await model.refreshAccountAccess()
        #expect(model.identity == nil && account.identity == nil)
        model.endSession() // A cancelled subscription can complete after the access check.
        #expect(model.failed && model.notice == IdentityIssue.accountDisabled.localizedDescription)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func sevenDayAccountRestrictionShowsItsDeadlineAndExistingSessionReturnsWhenServerTimePasses() async throws {
        let (reporter, _, _) = try await ModerationLoopback.registration()
        let (target, email, password) = try await ModerationLoopback.registration()
        let (moderator, _, _) = try await ModerationLoopback.registration(moderator: true)
        let uid = try #require(target.identity?.userID), id = UUID()
        let room = "account-expiry-" + UUID().uuidString
        let lounge = FirebaseLoungeService(account: target)
        let preferences = FirebasePrivatePreferences(account: target)
        let choice = SquadPreferences(personalized: false, favouriteGame: "VALORANT")
        _ = try await preferences.save(choice, basedOn: try await preferences.load())
        try await lounge.setJoined(true, room: room)
        let reports = FirebaseCaseService(account: reporter), review = FirebaseCaseService(account: moderator)
        try await reports.submitReport(id: id, subject: "account-fixture", reason: "Abuse", evidence: "Repeated incidents", reportedUID: uid)
        let pending = try await review.record(.reports, id: id.uuidString)
        let explanation = "Seven-day account restriction."
        let context = "Reviewer matched the repeated incidents to the same account."
        await #expect(throws: CaseServiceIssue.invalidInput("Add a private staff note describing what you checked.")) {
            _ = try await review.review(pending, decision: "accountSuspended", note: explanation, playerReason: .harassment)
        }
        #expect(try await review.record(.reports, id: id.uuidString) == pending)
        #expect(try await review.review(pending, decision: "accountSuspended", note: explanation,
                                        playerReason: .harassment, staffContext: context) == "accountSuspensionRequested")
        let receipt = try await ModerationLoopback.settled(reports, id: id, pending: "accountSuspensionRequested")
        try #require(receipt.status == "accountSuspended")
        #expect(receipt.reviewNote == explanation)
        #expect(try await review.staffContext(for: receipt) == context)
        await #expect(throws: CaseServiceIssue.denied) { _ = try await reports.staffContext(for: receipt) }
        let end = try #require(receipt.accountSuspensionEndsAt), decision = try #require(receipt.reviewedAt)
        #expect(abs(end.timeIntervalSince(decision) - 7 * 24 * 3600) < 0.002)
        let workspace = FirebaseWorkspaceModel(account: target)
        await workspace.refreshAccountAccess()
        #expect(workspace.access == .suspended(until: end))
        #expect(workspace.restrictionReason == .harassment)
        let ownNotice = target.configuration.firestoreURL.appendingPathComponent("accountBans/" + uid)
        let (privateBytes, status) = try await target.authorized(URLRequest(url: ownNotice))
        #expect(status == 200)
        let json = try #require(try JSONSerialization.jsonObject(with: privateBytes) as? [String: Any])
        let fields = try #require(json["fields"] as? [String:Any])
        #expect(Set(fields.keys) == ["playerReason", "suspendedUntil"])
        #expect(try await reporter.authorized(URLRequest(url: ownNotice)).1 == 403)
        #expect(try await moderator.authorized(URLRequest(url: ownNotice)).1 == 403)
        await #expect(throws: CaseServiceIssue.denied) { try await preferences.load() }
        await #expect(throws: CaseServiceIssue.denied) { try await lounge.membership(room: room) }
        let fresh = FirebaseWorkspaceModel(account: ModerationLoopback.client())
        _ = try await fresh.enterAccount(email: email, password: password, registering: false)
        #expect(fresh.access == .suspended(until: end))
        #expect(fresh.restrictionReason == .harassment)
        #expect(try await FirebasePrivatePreferences(account: reporter).load().uid == reporter.identity?.userID)

        // Accelerate only this disposable account's two deadlines; both rules still compare their server clock.
        try await accelerateExpiry(uid, until: Date().addingTimeInterval(2))
        await #expect(throws: CaseServiceIssue.denied) { try await preferences.load() }
        try await Task.sleep(for: .milliseconds(2250))
        await workspace.refreshAccountAccess()
        #expect(workspace.access == .available)
        #expect(workspace.restrictionReason == nil)
        #expect(try await preferences.load().squad == choice)
        try await lounge.setJoined(true, room: room)
        #expect(try await lounge.membership(room: room).joined)
        try await lounge.setJoined(false, room: room)
        _ = try await fresh.enterAccount(email: email, password: password, registering: false)
        #expect(fresh.access == .available)
    }

    private func accelerateExpiry(_ uid: String, until: Date) async throws {
        let config = FirebaseConfiguration.emulator
        let name = config.databaseName + "/documents/accountBans/" + uid
        let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(until)
        let write: [String: Any] = ["update": ["name": name, "fields": ["suspendedUntil": ["timestampValue": stamp]]],
            "currentDocument": ["exists": true]]
        let firestore = URL(string: config.firestoreURL.absoluteString + ":commit")!
        let rtdb = config.databaseOrigin.appendingPathComponent("accountBans/" + uid + ".json")
            .appending(queryItems: [URLQueryItem(name: "ns", value: "demo-nexus-default-rtdb")])
        for (url, method, body) in [(firestore, "POST", try JSONSerialization.data(withJSONObject: ["writes": [write]])),
                                    (rtdb, "PUT", Data(String(Int64(until.timeIntervalSince1970 * 1000)).utf8))] {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.httpBody = body
            request.setValue("Bearer owner", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let (_, response) = try await ModerationLoopback.isolatedRequest(request)
            try #require(response == 200)
        }
    }
}
