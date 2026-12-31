import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// End-user Swift REST calls against a disposable Auth + Firestore emulator session.
@main
struct IndividualReviewQueueSmoke {
    @MainActor static func main() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let playerMail = env["NEXUS_SMOKE_PLAYER_EMAIL"], let reviewerMail = env["NEXUS_SMOKE_REVIEWER_EMAIL"],
              let password = env["NEXUS_SMOKE_PASSWORD"] else { throw IdentityIssue.invalidCredentials }
        let player = FirebaseIdentityService(), reviewer = FirebaseIdentityService()
        let owner = try await player.register(email: playerMail, password: password)
        let moderator = try await reviewer.signIn(email: reviewerMail, password: password)
        guard moderator.isReviewer && !owner.isReviewer else { throw CaseServiceIssue.invalidResponse }
        let ownerAPI = FirebaseCaseService(account: player), reviews = FirebaseCaseService(account: reviewer)

        // One legitimate create-only Firestore commit gives two separate reports the exact same server timestamp.
        let ids = [UUID().uuidString, UUID().uuidString].sorted()
        let writes: [[String: Any]] = ids.map { id in
            let fields = ["reporterUID":owner.userID, "subjectID":"clip-" + id, "reason":"spam",
                          "evidence":"Repeated example message.", "status":"pending"].mapValues { ["stringValue":$0] }
            return ["update":["name":"projects/demo-nexus/databases/(default)/documents/moderationReports/" + id, "fields":fields],
                    "currentDocument":["exists":false], "updateTransforms":[["fieldPath":"createdAt","setToServerValue":"REQUEST_TIME"]]]
        }
        let commitURL = URL(string: player.configuration.firestoreURL.absoluteString + ":commit")!
        var create = URLRequest(url: commitURL)
        create.httpMethod = "POST"
        create.setValue("application/json", forHTTPHeaderField: "Content-Type")
        create.httpBody = try JSONSerialization.data(withJSONObject: ["writes": writes])
        let (_, created) = try await player.authorized(create)
        guard created == 200 else { throw CaseServiceIssue.invalidResponse }

        let matches = try await find(reviews, collection: .reports, status: .pending, ids: Set(ids))
        guard matches.map(\.id) == ids, let first = matches.first, let second = matches.last,
              first.submittedAt != nil, first.submittedAt == second.submittedAt else { throw CaseServiceIssue.invalidResponse }
        print("PASS Two equal-time pending reports appear once each across one-row pages, in document ID order")

        // Verify the backend itself applies list rules even when a player bypasses the client-side role gate.
        var forbidden = URLRequest(url: URL(string: player.configuration.firestoreURL.absoluteString + ":runQuery")!)
        forbidden.httpMethod = "POST"
        forbidden.setValue("application/json", forHTTPHeaderField: "Content-Type")
        forbidden.httpBody = try JSONSerialization.data(withJSONObject: [
            "structuredQuery": ["from": [["collectionId": "moderationReports"]], "limit": 1] as [String: Any]])
        let (_, status) = try await player.authorized(forbidden)
        guard status == 403 else { throw CaseServiceIssue.invalidResponse }
        do {
            try await ownerAPI.review(first, decision: "actioned", note: "Cannot authorize")
            throw CaseServiceIssue.invalidResponse
        } catch CaseServiceIssue.denied {}
        print("PASS Player cannot list the real Firestore review queue or decide their own submission")

        try await reviews.review(first, decision: "actioned", note: "First documented outcome")
        try await reviews.review(second, decision: "dismissed", note: "Second documented outcome")
        do {
            try await reviews.review(first, decision: "dismissed", note: "Stale retry")
            throw CaseServiceIssue.invalidResponse
        } catch CaseServiceIssue.denied {} catch CaseServiceIssue.conflict {}
        let actioned = try await find(reviews, collection: .reports, status: .actioned, ids: [first.id])
        let dismissed = try await find(reviews, collection: .reports, status: .dismissed, ids: [second.id])
        let firstReceipt = try await ownerAPI.record(.reports, id: first.id)
        guard actioned.first?.id == first.id, dismissed.first?.id == second.id, firstReceipt.status == "actioned",
              firstReceipt.reviewerUID == moderator.userID, firstReceipt.reviewNote == "First documented outcome",
              firstReceipt.reviewedAt != nil, firstReceipt.submittedAt != nil else { throw CaseServiceIssue.invalidResponse }
        print("PASS Each report moves into its own terminal outcome and the owner reads the server decision history")

        try await ownerAPI.apply(displayName: "Practice coach", game: "Chess", statement: "I teach openings.")
        let pending = try await find(reviews, collection: .applications, status: .pending, ids: [owner.userID])
        guard let candidate = pending.first else { throw CaseServiceIssue.invalidResponse }
        try await reviews.review(candidate, decision: "approved", note: "Applicant statement reviewed", staffContext: "Independent coach criteria checked in the local fixture.")
        let verified = try await find(reviews, collection: .applications, status: .approved, ids: [owner.userID])
        let application = try await ownerAPI.record(.applications, id: owner.userID)
        guard verified.first?.status == "approved", application.reviewNote == "Applicant statement reviewed",
              application.reviewedAt != nil, player.identity?.isReviewer == false else { throw CaseServiceIssue.invalidResponse }
        print("PASS Coach submission moves from Pending to Approved and a fresh owner read carries the audit note")
    }

    @MainActor private static func find(_ service: FirebaseCaseService, collection: CaseCollection,
                                        status: ReviewStatus, ids: Set<String>) async throws -> [ConnectedCase] {
        var found: [ConnectedCase] = [], seen: Set<String> = []
        var cursor: FirebaseCaseService.ReviewCursor?
        for _ in 0..<64 {
            let page = try await service.reviewQueue(collection, status: status, after: cursor, pageSize: 1)
            guard page.records.count <= 1 else { throw CaseServiceIssue.invalidResponse }
            for row in page.records {
                guard row.status == status.rawValue, seen.insert(row.id).inserted else { throw CaseServiceIssue.invalidResponse }
                if ids.contains(row.id) { found.append(row) }
            }
            if found.count == ids.count { return found }
            guard let next = page.next else { break }
            cursor = next
        }
        throw CaseServiceIssue.invalidResponse
    }
}
