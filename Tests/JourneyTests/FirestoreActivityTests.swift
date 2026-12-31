import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import EmulatorTestSupport
@testable import NexusDiscoveryCore

@Suite @MainActor
struct FirestoreActivityTests {
    private let collection = "projects/demo-nexus/databases/(default)"
    private let stamp = "2026-12-12T08:01:02.123456Z"

    @Test func draftCreationIsNotAnUploadOrApproval() {
        #expect(CommunityEvent.clip.field == "createdAt")
        #expect(CommunityEvent.clip.rawValue == "Clip drafts started")
        #expect(CommunityEvent.decision.field == "reviewedAt")
    }

    @Test func minimalProjectionAndTimeWindow() throws {
        for kind in CommunityEvent.allCases {
            let end = Date()
            let req = try ActivitySnapshot.request(kind, since: end.addingTimeInterval(-86400), until: end,
                                                   base: FirebaseConfiguration.emulator.firestoreURL)
            let payload = try #require(req.httpBody)
            let decoded = try JSONSerialization.jsonObject(with: payload)
            let body = try #require(decoded as? [String: Any])
            let query = try #require(body["structuredQuery"] as? [String: Any])
            let projection = try #require(query["select"] as? [String: [[String: String]]])
            #expect(projection["fields"] == [["fieldPath": kind.field]])
            #expect((query["limit"] as? Int) == ActivitySnapshot.maximum + 1)
            let source = try #require(query["from"] as? [[String: String]])
            #expect(source == [["collectionId": kind.collection]])
            #expect(req.url?.path.hasSuffix(":runQuery") == true)
            let filter = try #require(query["where"] as? [String: Any])
            let compound = try #require(filter["compositeFilter"] as? [String: Any])
            let clauses = try #require(compound["filters"] as? [[String: [String: Any]]])
            #expect(clauses.compactMap { $0["fieldFilter"]?["op"] as? String } == ["GREATER_THAN_OR_EQUAL", "LESS_THAN"])
        }
    }

    @Test func rejectsOverflowAndInconsistentSnapshots() throws {
        func row(_ id: String, _ date: String) -> [String: Any] {
            ["document": ["name": collection + "/documents/moderationReports/" + id,
                          "fields": ["createdAt": ["timestampValue": date]]]]
        }
        func read(_ records: [[String: Any]]) throws -> [ActivitySnapshot.Entry] {
            try ActivitySnapshot.decode(JSONSerialization.data(withJSONObject: records), event: .report, prefix: collection)
        }
        #expect(try read([row("one", stamp), row("one", stamp), row("two", stamp)]).count == 2)
        #expect(try read([["readTime": stamp]]).isEmpty)
        #expect(throws: ActivitySnapshot.Issue.tooMany) {
            _ = try read((0...ActivitySnapshot.maximum).map { row(String($0), stamp) })
        }
        #expect(throws: ActivitySnapshot.Issue.malformed) { _ = try read([row("one", "bad time")]) }
        #expect(throws: ActivitySnapshot.Issue.malformed) { _ = try read([row("one", stamp), row("one", "2026-12-13T08:02:02Z")]) }
        #expect(throws: ActivitySnapshot.Issue.malformed) { _ = try read([]) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func liveLocalCountsAreScopedAndRefreshDoesNotIncrement() async throws {
        let (user, _, _) = try await ModerationLoopback.registration()
        let (admin, _, _) = try await ModerationLoopback.registration(moderator: true)
        let service = FirestoreActivity(account: admin)
        let ordinary = FirestoreActivity(account: user)
        await #expect(throws: ActivitySnapshot.Issue.denied) { _ = try await ordinary.load(days: 1) }
        for event in CommunityEvent.allCases {
            let req = try ActivitySnapshot.request(event, since: Date().addingTimeInterval(-86400), until: Date(),
                                                   base: user.configuration.firestoreURL)
            let (_, status) = try await user.authorized(req)
            #expect(status == 403)
        }
        try await Task.sleep(for: .milliseconds(1100))
        let before = try await service.load(days: 1)
        let id = UUID()
        let cases = FirebaseCaseService(account: user)
        try await cases.submitReport(id: id, subject: "clip", reason: "Review", evidence: "Private fixture")
        try await cases.apply(displayName: "Analytics Pilot", game: "Rocket League", statement: "Practice and review")
        let queue = FirebaseCaseService(account: admin)
        let target = try await queue.record(.reports, id: id.uuidString)

        _ = try await queue.review(target, decision: "dismissed", note: "Reviewed the fictional report.")
        try await Task.sleep(for: .milliseconds(1100))
        let end = Date()
        let after = try await service.load(days: 1, now: end)
        #expect(after.count(.report) == before.count(.report) + 1)
        #expect(after.count(.application) == before.count(.application) + 1)
        #expect(after.count(.decision) == before.count(.decision) + 1)
        #expect(after.count(.clip) == before.count(.clip))
        #expect(try await service.load(days: 1, now: end) == after)
        admin.signOut()
        await #expect(throws: ActivitySnapshot.Issue.denied) { _ = try await service.load(days: 7) }
    }
}
