import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import EmulatorTestSupport
@testable import NexusDiscoveryCore

@Suite @MainActor
struct ReportReceiptJourneyTests {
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
