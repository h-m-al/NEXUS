import Foundation

@main
private struct VoiceReviewSmoke {
    struct Login: Decodable {
        let email: String
        let password: String

        @MainActor func signIn() async throws -> FirebaseIdentityService {
            let service = FirebaseIdentityService(configuration: .emulator)
            _ = try await service.signIn(email: email, password: password)
            return service
        }
    }

    struct Fixture: Decodable {
        let room: String
        let reporter: Login
        let target: Login
        let reviewer: Login
    }

    @MainActor static func main() async throws {
        guard let input = ProcessInfo.processInfo.environment["NEXUS_VOICE_REVIEW_FIXTURE"] else {
            throw CaseServiceIssue.invalidResponse
        }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(input.utf8))
        let target = try await fixture.target.signIn()
        guard let uid = target.identity?.userID else { throw IdentityIssue.signInAgain }
        if CommandLine.arguments.dropFirst().first == "squad" {
            let reporter = try await fixture.reporter.signIn()
            guard let owner = reporter.identity?.userID, let squad = FirebaseSquadCatalog.squad(forRoom: fixture.room) else {
                throw CaseServiceIssue.invalidResponse
            }
            let listing = ConnectedSquadListing(id: squad, ownerUID: owner, title: "Practice duo", goal: "Practice retakes",
                                               game: "VALORANT", rank: "Gold", language: "English", style: "Competitive", capacity: 2)
            try await FirebaseSquadDirectory(account: reporter).create(listing)
            let found = try await FirebaseSquadDirectory(account: target).listings()
            guard found.contains(listing) else { throw CaseServiceIssue.missing }
            _ = try await FirebaseSquadMembership(account: target).join(squad)
            for actor in [reporter, target] {
                try await FirebaseLoungeService(account: actor).setJoined(true, room: fixture.room)
            }
            return
        }
        if CommandLine.arguments.dropFirst().first == "rejoin" {
            let lounge = FirebaseLoungeService(account: target)
            guard try await !lounge.membership(room: fixture.room).joined else { throw CaseServiceIssue.invalidResponse }
            do { try await lounge.setJoined(true, room: fixture.room) }
            catch let restriction as LoungeSuspension {
                print(Int64((restriction.endsAt.timeIntervalSince1970 * 1000).rounded()))
                return
            }
            throw CaseServiceIssue.invalidResponse
        }
        let reports = FirebaseCaseService(account: try await fixture.reporter.signIn())
        let moderation = FirebaseCaseService(account: try await fixture.reviewer.signIn())
        let person = LoungeReportTarget(room: fixture.room, memberUID: uid, label: "Member 1")
        let id = UUID()
        try await reports.submitReport(id: id, subject: person.subject, reason: "Lounge conduct",
                                       evidence: "Disposable voice test.", reportedUID: person.memberUID)
        var cursor: FirebaseCaseService.ReviewCursor?
        repeat {
            let page = try await moderation.reviewQueue(.reports, status: .pending, after: cursor)
            if let report = page.records.first(where: { $0.id == id.uuidString }) {
                _ = try await moderation.review(report, decision: "suspended", note: "Seven-day lounge suspension.")
                let receipt = try await reports.record(.reports, id: report.id)
                let listed = try await reports.myReports().records
                guard listed.contains(where: { $0.id == receipt.id && $0.status == "suspended" }),
                      receipt.status == "suspended", receipt.reportedUID == uid,
                      let deadline = receipt.suspensionEndsAt else { throw CaseServiceIssue.invalidResponse }
                print(Int64((deadline.timeIntervalSince1970 * 1000).rounded(.up)))
                return
            }
            cursor = page.next
        } while cursor != nil
        throw CaseServiceIssue.missing
    }
}
