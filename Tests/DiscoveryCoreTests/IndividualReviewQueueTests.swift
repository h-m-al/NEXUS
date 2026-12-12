import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import NexusDiscoveryCore

@Suite @MainActor
struct IndividualReviewQueueTests {
    private let timestamp = "2026-12-12T08:01:02.123456Z"

    private func json(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    private func api(reviewer: Bool = true, transport: @escaping FirebaseIdentityService.Transport) async throws -> FirebaseCaseService {
        let claims = try json(["moderator": reviewer]).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let reply = try json(["localId": "review-user", "idToken": "head.\(claims).fixture"])
        let account = FirebaseIdentityService { request in
            if request.url?.port == 9099 { return (reply, 200) }
            return try await transport(request)
        }
        _ = try await account.signIn(email: "review@example.test", password: "fixture-only")
        return FirebaseCaseService(account: account)
    }

    private func row(_ id: String, _ status: ReviewStatus, collection: CaseCollection = .reports) -> [String: Any] {
        let isReport = collection == .reports
        var fields: [String: [String: String]] = [
            collection.ownerField: ["stringValue": "submitter"], isReport ? "subjectID" : "displayName": ["stringValue": "Target"],
            isReport ? "reason" : "game": ["stringValue": "Detail"], isReport ? "evidence" : "statement": ["stringValue": "Evidence"],
            "status": ["stringValue": status.rawValue], "createdAt": ["timestampValue": timestamp]
        ]
        if status != .pending {
            fields["reviewedAt"] = ["timestampValue": timestamp]
            fields["reviewedBy"] = ["stringValue": "review-user"]
            fields["reviewNote"] = ["stringValue": "Decision evidence"]
        }
        return ["document": ["name": "projects/demo-nexus/databases/(default)/documents/\(collection.rawValue)/\(id)",
                             "fields": fields, "updateTime": timestamp]]
    }

    @Test func boundedQueryUsesBothCursorValuesAndPreservesFractionalTimestamp() async throws {
        let ids = ["case-a", "case-b", "case-c"]
        var requests: [[String: Any]] = []
        let service = try await api { request in
            #expect(request.httpMethod == "POST" && request.url?.path.hasSuffix("documents:runQuery") == true)
            #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)
            let bytes = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            requests.append(try #require(body["structuredQuery"] as? [String: Any]))
            let rows = requests.count == 1 ? ids : ["case-c"]
            return (try self.json(rows.map { self.row($0, .pending) }), 200)
        }
        let first = try await service.reviewQueue(.reports, status: .pending, pageSize: 2)
        let next = try #require(first.next)
        #expect(first.records.map(\.id) == ["case-a", "case-b"] && next.timestamp == timestamp)
        let last = try await service.reviewQueue(.reports, status: .pending, after: next, pageSize: 2)
        #expect(last.records.map(\.id) == ["case-c"] && last.next == nil)
        #expect(requests[0]["limit"] as? Int == 3)
        let order = try #require(requests[0]["orderBy"] as? [[String: Any]])
        #expect(order.map { ($0["field"] as? [String: String])?["fieldPath"] } == ["createdAt", "__name__"])
        #expect(order.allSatisfy { $0["direction"] as? String == "ASCENDING" })
        let start = try #require(requests[1]["startAt"] as? [String: Any])
        #expect(start["before"] as? Bool == false)
        #expect(start["values"] as? [[String: String]] == [["timestampValue": timestamp],
            ["referenceValue": "projects/demo-nexus/databases/(default)/documents/moderationReports/case-b"]])
    }

    @Test func coachOutcomeUsesServerFilterAndReturnsRecordedAuditDetails() async throws {
        let service = try await api { request in
            let bytes = try #require(request.httpBody)
            let payload = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            let query = try #require(payload["structuredQuery"] as? [String: Any])
            let filter = try #require((query["where"] as? [String: Any])?["fieldFilter"] as? [String: Any])
            #expect(filter["value"] as? [String: String] == ["stringValue": "approved"])
            let order = try #require(query["orderBy"] as? [[String: Any]])
            #expect((order[0]["field"] as? [String: String])?["fieldPath"] == "reviewedAt")
            #expect(order.allSatisfy { $0["direction"] as? String == "DESCENDING" })
            return (try self.json([self.row("submitter", .approved, collection: .applications)]), 200)
        }
        let page = try await service.reviewQueue(.applications, status: .approved)
        let record = try #require(page.records.first)
        #expect(record.submittedAt != nil && record.reviewedAt != nil && record.reviewerUID == "review-user")
        #expect(record.reviewNote == "Decision evidence" && page.next == nil)
    }

    @Test func ordinaryUsersMismatchedFiltersInvalidCursorsAndOversizedPagesCannotIssueQueries() async throws {
        var calls = 0
        let transport: FirebaseIdentityService.Transport = { _ in calls += 1; return (Data(), 403) }
        let player = try await api(reviewer: false, transport: transport)
        await #expect(throws: CaseServiceIssue.denied) { try await player.reviewQueue(.reports, status: .pending) }
        let reviewer = try await api(transport: transport)
        let cursor = FirebaseCaseService.ReviewCursor(collection: .applications, status: .approved,
                                                      timestamp: timestamp, documentID: "applicant")
        await #expect(throws: CaseServiceIssue.self) { try await reviewer.reviewQueue(.reports, status: .pending, after: cursor) }
        await #expect(throws: CaseServiceIssue.self) { try await reviewer.reviewQueue(.applications, status: .dismissed) }
        for count in [0, 26] {
            await #expect(throws: CaseServiceIssue.self) { try await reviewer.reviewQueue(.reports, status: .pending, pageSize: count) }
        }
        #expect(calls == 0)
    }

    @Test func emptyQueuePermissionLossMissingIndexAndMalformedServerRowsRemainDistinct() async throws {
        let empty = try await api { _ in (try self.json([["readTime": self.timestamp]]), 200) }
        let page = try await empty.reviewQueue(.applications, status: .rejected)
        #expect(page.records.isEmpty && page.next == nil)
        let denied = try await api { _ in (Data(), 403) }
        await #expect(throws: CaseServiceIssue.denied) { try await denied.reviewQueue(.reports, status: .pending) }
        let missingIndex = try await api { _ in (try self.json(["error": ["status": "FAILED_PRECONDITION"]]), 400) }
        await #expect(throws: CaseServiceIssue.queueUnavailable) { try await missingIndex.reviewQueue(.reports, status: .pending) }
        let malformed = try await api { _ in (try self.json([self.row("case", .dismissed)]), 200) }
        await #expect(throws: CaseServiceIssue.invalidResponse) { try await malformed.reviewQueue(.reports, status: .pending) }
    }
}
