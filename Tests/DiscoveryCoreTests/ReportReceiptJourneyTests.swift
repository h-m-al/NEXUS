import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import EmulatorTestSupport
@testable import NexusDiscoveryCore

@Suite @MainActor
struct ReportReceiptJourneyTests {
    @Test func coachDirectoryLabelsAcceptGameTitlesAndRejectPrivateOrHiddenContent() {
        let uid = "fictionalApplicant123"
        for label in ["Sky Vale", "كرة القدم", "Counter-Strike 2", "Tom Clancy’s Rainbow Six Siege", "Call of Duty: Black Ops 6", "Game (A+B)"] {
            #expect(PublicCoachFields.issue(name: label, game: label, applicant: uid) == nil)
        }
        for value in ["", "123", "Player 123456", "user@example.test", "public  name", " Élan", "X\u{FE0F}",
                      "Ghost\u{200B}Name", "Ｓky", "send your password", uid, "Pilot " + uid, "reviewer", String(repeating: "A", count: 101)] {
            #expect(PublicCoachFields.issue(name: value, game: "Chess", applicant: uid, reviewer: "reviewer") != nil)
            #expect(PublicCoachFields.issue(name: "Pilot", game: value, applicant: uid, reviewer: "reviewer") != nil)
        }
    }

    @Test func approvalWritesOnePrivateContextAndNeverCopiesItToTheReceipt() async throws {
        let claims = Data(#"{"moderator":true}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let fixture = try JSONSerialization.data(withJSONObject: ["localId": "staff", "idToken": "header." + claims + ".fixture"])
        var commits = [Data]()
        let account = FirebaseIdentityService { request in
            if request.url?.port == 9099 { return (fixture, 200) }
            guard request.url?.path.hasSuffix(":commit") == true, let data = request.httpBody else { return (Data(), 403) }
            commits.append(data)
            return (Data(#"{"commitTime":"2026-12-01T08:00:00Z"}"#.utf8), 200)
        }
        _ = try await account.signIn(email: "staff@example.test", password: "fixture-only")
        let desk = FirebaseCaseService(account: account)
        let pending = ConnectedCase(id: "pilot", collection: .applications, owner: "pilot", subject: "Sky Vale",
                                    detail: "Chess", evidence: "Opening lessons", status: "pending", reviewNote: nil,
                                    version: "2026-12-01T07:00:00Z")
        let reason = "Your experience matches the coaching criteria."
        let context = "Checked the alias and teaching examples."
        for invalid in ["", "  ", reason, reason.uppercased()] {
            await #expect(throws: CaseServiceIssue.self) {
                _ = try await desk.review(pending, decision: "approved", note: reason, staffContext: invalid)
            }
        }
        #expect(commits.isEmpty)
        #expect(try await desk.review(pending, decision: "approved", note: reason, staffContext: context) == "approved")
        try #require(commits.count == 1)
        let payload = try #require(JSONSerialization.jsonObject(with: commits[0]) as? [String: Any])
        let writes = try #require(payload["writes"] as? [[String: Any]])
        try #require(writes.count == 2)
        let receipt = try #require(writes[0]["update"] as? [String: Any])
        let fields = try #require(receipt["fields"] as? [String: [String: String]])
        #expect(Set(fields.keys) == ["status", "reviewedBy", "reviewNote"])
        #expect(fields["reviewNote"]?["stringValue"] == reason)
        let staff = try #require(writes[1]["update"] as? [String: Any])
        #expect((staff["name"] as? String)?.hasSuffix("/coachApplications/pilot/reviewContext/staff") == true)
        let privateFields = try #require(staff["fields"] as? [String: [String: String]])
        #expect(privateFields["author"]?["stringValue"] == "staff")
        #expect(privateFields["context"]?["stringValue"] == context)
        #expect(writes[1]["currentDocument"] as? [String: Bool] == ["exists": false])
        #expect(writes[1]["updateTransforms"] as? [[String: String]] == [["fieldPath":"createdAt","setToServerValue":"REQUEST_TIME"]])
    }

    @Test func receiptLookupPreservesExactFirestoreDocumentID() {
        let mixed = "7f10d4Ac-c30D-49B9-8d88-d09545F59925"
        for id in [mixed, mixed.lowercased(), mixed.uppercased()] {
            #expect(ConnectedCase.reportID(from: "  \(id)\n") == id)
        }
        for invalid in ["", "not a UUID", mixed + "/extra", "reports/" + mixed, String(mixed.dropLast())] {
            #expect(ConnectedCase.reportID(from: invalid) == nil)
        }
    }

    @Test func onlyAMatchingReadbackCanConfirmAnUncertainDecision() throws {
        let staff = "staff"
        func row(_ version: String, _ status: String = "pending", by user: String? = nil, id: String = "case") -> ConnectedCase {
            ConnectedCase(id: id, collection: .reports, owner: "creator", subject: "lounge-ranked",
                          detail: "Harassment", evidence: "Evidence", status: status, reviewNote: nil,
                          version: version, reviewerUID: user, reportedUID: "target")
        }
        let before = row("v1")
        #expect(try before.readback(after: before, reviewer: staff, requested: "warned") == .unchanged)
        #expect(try row("v2").readback(after: before, reviewer: staff, requested: "warned") == .changed)
        var reserved = row("v2", by: staff)
        reserved.suspensionRequestedAt = Date()
        #expect(try reserved.readback(after: before, reviewer: staff, requested: "suspended") == .resumeSuspension)
        for (status, requested) in [("warned","warned"), ("banRequested","banned"), ("accountSuspensionRequested","accountSuspended")] {
            let current = row("v2", status, by: staff)
            #expect(try current.readback(after: before, reviewer: staff, requested: requested) == .recorded)
        }
        for (status, requested) in [("dismissed","warned"), ("banUnavailable","banned"), ("elapsed","suspended")] {
            let current = row("v2", status, by: staff)
            #expect(try current.readback(after: before, reviewer: staff, requested: requested) == .otherDecision)
        }
        let different = row("v2", "warned", by: "different")
        #expect(try different.readback(after: before, reviewer: staff, requested: "warned") == .otherReviewer)
        for invalid in [row("v2","warned"), row("v1","warned",by: staff), row("v2","warned",by: staff,id: "wrong")] {
            #expect(throws: CaseServiceIssue.invalidResponse) {
                _ = try invalid.readback(after: before, reviewer: staff, requested: "warned")
            }
        }
        #expect(throws: CaseServiceIssue.denied) {
            _ = try different.readback(after: before, reviewer: "target", requested: "warned")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func coachApplicationResumesAcrossSignInWithoutAllowingAnotherPlayerToOpenIt() async throws {
        let account = FirebaseIdentityService(configuration: .emulator)
        let email = UUID().uuidString + "@example.test", password = UUID().uuidString
        let owner = try await account.register(email: email, password: password)
        let cases = FirebaseCaseService(account: account)
        #expect(try await cases.myApplication() == nil)
        await #expect(throws: CaseServiceIssue.self) {
            try await cases.apply(displayName: "pilot@example.test", game: "Rocket League", statement: "Replay review")
        }
        await #expect(throws: CaseServiceIssue.self) {
            try await cases.apply(displayName: "Coach Pilot", game: "Contact 123456", statement: "Replay review")
        }
        #expect(try await cases.myApplication() == nil)
        try await cases.apply(displayName: "Coach Pilot", game: "Rocket League", statement: "Replay review and training sessions")
        let first = try #require(try await cases.myApplication())
        #expect(first.owner == owner.userID && first.id == owner.userID && first.status == "pending")
        await #expect(throws: CaseServiceIssue.conflict) {
            try await cases.apply(displayName: "Replace", game: "Rocket League", statement: "Attempt to overwrite a pending request")
        }
        account.signOut()
        await #expect(throws: IdentityIssue.signInAgain) { _ = try await cases.myApplication() }
        _ = try await account.register(email: UUID().uuidString + "@example.test", password: UUID().uuidString)
        #expect(try await cases.myApplication() == nil)
        await #expect(throws: CaseServiceIssue.denied) { _ = try await cases.record(.applications, id: owner.userID) }
        account.signOut()
        _ = try await account.signIn(email: email, password: password)
        #expect(try await cases.myApplication() == first)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func receiptsSurviveSignInAndPageOnlyThroughTheReportersCases() async throws {
        let account = FirebaseIdentityService(configuration: .emulator)
        let other = FirebaseIdentityService(configuration: .emulator)
        let email = UUID().uuidString + "@example.test", password = UUID().uuidString
        let reporter = try await account.register(email: email, password: password)
        let target = try await other.register(email: UUID().uuidString + "@example.test", password: UUID().uuidString)
        let cases = FirebaseCaseService(account: account), peerCases = FirebaseCaseService(account: other)
        let selected = LoungeReportTarget(room: "ranked", memberUID: target.userID, label: "Member 2")
        let ids = (0..<3).map { _ in UUID() }
        for id in ids {
            try await cases.submitReport(id: id, subject: selected.subject, reason: "Room conduct",
                                         evidence: "Test report", reportedUID: selected.memberUID)
        }
        try await peerCases.submitReport(id: UUID(), subject: "clip", reason: "An unrelated case", evidence: "Test")
        account.signOut()
        _ = try await account.signIn(email: email, password: password)
        let first = try await cases.myReports(pageSize: 2)
        let next = try #require(first.next)
        let last = try await cases.myReports(after: next, pageSize: 2)
        let all = first.records + last.records
        #expect(Set(all.map(\.id)) == Set(ids.map(\.uuidString)))
        #expect(all.count == 3 && last.next == nil)
        #expect(all.allSatisfy { $0.reportedUID == target.userID && $0.subject == "lounge-ranked" })
        #expect(try await peerCases.myReports().records.count == 1)
        await #expect(throws: IdentityIssue.signInAgain) { _ = try await peerCases.myReports(after: next) }
        // Even with a valid signed-in account, the backend checks the query ownership.
        var list = URLRequest(url: URL(string: other.configuration.firestoreURL.absoluteString + ":runQuery")!)
        list.httpMethod = "POST"
        list.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let query: [String: Any] = ["from": [["collectionId": "moderationReports"]], "limit": 10,
            "where": ["fieldFilter": ["field": ["fieldPath": "reporterUID"], "op": "EQUAL",
                                      "value": ["stringValue": reporter.userID]]]]
        list.httpBody = try JSONSerialization.data(withJSONObject: ["structuredQuery": query])
        #expect(try await other.authorized(list).1 == 403)
        await #expect(throws: CaseServiceIssue.denied) { _ = try await peerCases.record(.reports, id: ids[0].uuidString) }
    }
}
