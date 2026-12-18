import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import NexusDiscoveryCore

@Suite @MainActor struct ConnectedWarningTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"))
    func confirmedWarningIsDeliveredPrivatelyAndAcknowledgedOnceAfterSignIn() async throws {
        let (reporter, _, _) = try await ModerationLoopback.registration()
        let (target, email, password) = try await ModerationLoopback.registration()
        let (moderator, _, _) = try await ModerationLoopback.registration(moderator: true)
        let (other, _, _) = try await ModerationLoopback.registration()
        let targetID = try #require(target.identity?.userID)
        let id = UUID()
        let cases = FirebaseCaseService(account: reporter), review = FirebaseCaseService(account: moderator)
        try await cases.submitReport(id: id, subject: "room-fixture", reason: "Disruption", evidence: "Repeated insults", reportedUID: targetID)
        let item = try await review.record(.reports, id: id.uuidString)
        await #expect(throws: CaseServiceIssue.denied) { try await cases.review(item, decision: "warned", note: "Unapproved") }
        let message = "Please keep voice chat respectful."
        #expect(try await review.review(item, decision: "warned", note: message) == "warned")
        let receipt = try await cases.record(.reports, id: id.uuidString)
        #expect(receipt.status == "warned" && receipt.reviewNote != message)
        let path = target.configuration.firestoreURL.appendingPathComponent("accountWarnings").appendingPathComponent(targetID)
            .appendingPathComponent("notices").appendingPathComponent(id.uuidString)
        for outsider in [reporter, other, moderator] {
            #expect(try await outsider.authorized(URLRequest(url: path)).1 == 403)
        }
        target.signOut()
        let reopened = ModerationLoopback.client()
        _ = try await reopened.signIn(email: email, password: password)
        let warnings = FirebasePlayerWarnings(account: reopened)
        #expect(try await warnings.hasUnread())
        let notice = try #require(try await warnings.page().notices.first)
        #expect(notice.id == id.uuidString && notice.message == message && notice.acknowledgedAt == nil)
        try await warnings.acknowledge(notice)
        try await warnings.acknowledge(notice)
        #expect(try await !warnings.hasUnread())
        reopened.signOut()
        _ = try await reopened.signIn(email: email, password: password)
        #expect(try await warnings.page().notices.first?.acknowledgedAt != nil)
    }
}
