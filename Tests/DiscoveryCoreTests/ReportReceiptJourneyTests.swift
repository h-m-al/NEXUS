import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import NexusDiscoveryCore

@Suite @MainActor
struct ReportReceiptJourneyTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"))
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
