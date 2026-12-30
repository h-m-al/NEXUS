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

    @Test func reportDraftDistinguishesSeatsAndManualEditsWithinTheSameRoom() {
        let first = LoungeReportTarget(room: "commons", memberUID: "first", label: "Teammate")
        let other = LoungeReportTarget(room: "commons", memberUID: "other", label: "Teammate")
        var draft = ConnectedReportDraft(subject: first.subject, reportedUID: first.memberUID, member: first)
        #expect(!draft.hasEdits && !draft.ready)
        let retry = draft.id
        draft.reason = "Conduct"
        draft.evidence = "Statement for the first member"
        #expect(draft.hasEdits && draft.ready && draft.id == retry)
        let same = ConnectedReportDraft(subject: first.subject, reportedUID: first.memberUID, member: first)
        let next = ConnectedReportDraft(subject: other.subject, reportedUID: other.memberUID, member: other)
        #expect(draft.matches(same) && !draft.matches(next) && !draft.matches(.init()))
        #expect(next.id != draft.id && next.evidence.isEmpty && !next.ready)
        draft.evidence = String(repeating: "a", count: 4097)
        #expect(!draft.ready && draft.issue != nil)
        var manual = ConnectedReportDraft()
        manual.subject = "clip-id"
        #expect(manual.hasEdits && !manual.matches(.init(subject: "clip-id", item: "New clip")))
        manual.reason = "   "
        #expect(!manual.ready)
    }

    @Test func onlyMissingApplicationOpensTheApplicantEditor() async throws {
        let wrong = try json(try #require(row("review-user", .pending, collection: .applications)["document"]))
        let cases = try await api(reviewer: false) { _ in (wrong, 200) }
        await #expect(throws: CaseServiceIssue.invalidResponse) { _ = try await cases.myApplication() }
        let forbidden = try await api(reviewer: false) { _ in (Data(), 403) }
        await #expect(throws: CaseServiceIssue.denied) { _ = try await forbidden.myApplication() }
        let unavailable = try await api(reviewer: false) { _ in (Data(), 503) }
        await #expect(throws: CaseServiceIssue.unavailable) { _ = try await unavailable.myApplication() }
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

    @Test func allStatusesPageWithoutDroppingTiesOrChangingDirection() async throws {
        var queries: [[String: Any]] = []
        let service = try await api { request in
            let body = try #require(request.httpBody)
            let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let query = try #require(object["structuredQuery"] as? [String: Any])
            queries.append(query)
            let rows = queries.count == 1
                ? [self.row("case-c", .dismissed), self.row("case-b", .pending), self.row("case-a", .warned)]
                : [self.row("case-a", .warned)]
            return (try self.json(rows), 200)
        }
        let page = try await service.reviewQueue(.reports, status: nil, pageSize: 2, oldestFirst: false)
        #expect(page.records.map(\.status) == ["dismissed", "pending"])
        let cursor = try #require(page.next)
        #expect(cursor.reviewer == "review-user" && cursor.status == nil && cursor.documentID == "case-b")
        await #expect(throws: CaseServiceIssue.self) {
            try await service.reviewQueue(.reports, status: nil, after: cursor, oldestFirst: true)
        }
        await #expect(throws: CaseServiceIssue.self) {
            try await service.reviewQueue(.reports, status: .pending, after: cursor, oldestFirst: false)
        }
        var other = cursor
        other.reviewer = "another-reviewer"
        await #expect(throws: CaseServiceIssue.self) {
            try await service.reviewQueue(.reports, status: nil, after: other, oldestFirst: false)
        }
        let last = try await service.reviewQueue(.reports, status: nil, after: cursor, pageSize: 2, oldestFirst: false)
        #expect(queries.count == 2 && queries.allSatisfy { $0["where"] == nil })
        let order = try #require(queries[0]["orderBy"] as? [[String: Any]])
        #expect(order.compactMap { ($0["field"] as? [String: String])?["fieldPath"] } == ["createdAt", "__name__"])
        #expect(order.allSatisfy { $0["direction"] as? String == "DESCENDING" })
        #expect(last.next == nil && (page.records + last.records).map(\.id) == ["case-c", "case-b", "case-a"])
        let start = try #require(queries[1]["startAt"] as? [String: Any])
        #expect(start["before"] as? Bool == false)
    }

    @Test func allQueueRejectsDuplicateRowsAndHidesUnauthorizedRecords() async throws {
        let apiWithDuplicates = try await api { _ in
            (try self.json([self.row("case", .pending), self.row("case", .dismissed)]), 200)
        }
        await #expect(throws: CaseServiceIssue.invalidResponse) {
            try await apiWithDuplicates.reviewQueue(.reports, status: nil)
        }
        let ordinary = try await api(reviewer: false) { _ in
            Issue.record("An ordinary player must not send a reviewer request")
            return (Data(), 403)
        }
        await #expect(throws: CaseServiceIssue.denied) { try await ordinary.reviewQueue(.reports, status: nil) }
    }

    @Test func voiceAndPrivateMessagesStayDiscoverableWithoutInventingRemovalRights() throws {
        var entry = ConnectedCase(id: "a", collection: .reports, owner: "sender", subject: "lounge-commons",
                                  detail: "Disruption", evidence: "First-hand description", status: "pending",
                                  reviewNote: nil, version: timestamp)
        entry.reportedUID = "target"
        #expect(ConnectedCase.ReportFilter.allCases.first == .all)
        #expect(ConnectedCase.ReportFilter.voice.includes(entry) && ConnectedCase.ReportFilter.users.includes(entry))
        #expect(!ConnectedCase.ReportFilter.messages.includes(entry))
        #expect(entry.decisions(for: "sender").isEmpty && entry.decisions(for: "target").isEmpty)
        #expect(!entry.decisions(for: "moderator").contains("removed"))
        let message = ConnectedCase(id: "b", collection: .reports, owner: "sender", subject: "dm-123",
                                    detail: "Spam", evidence: "Repeated messages", status: "pending",
                                    reviewNote: nil, version: timestamp)
        #expect(ConnectedCase.ReportFilter.messages.includes(message))
        let application = ConnectedCase(id: "app", collection: .applications, owner: "applicant", subject: "Player",
                                        detail: "Rocket League", evidence: "  ", status: "pending",
                                        reviewNote: nil, version: timestamp)
        #expect(application.decisions(for: "moderator") == ["rejected"])
    }
}
