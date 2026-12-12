import Foundation

/// Real client exercise for the three loopback Firebase emulators. Secrets are ephemeral test fixtures.
@main
struct FirebaseWorkspaceSmoke {
    @MainActor static func main() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let playerMail = env["NEXUS_SMOKE_PLAYER_EMAIL"], let reviewerMail = env["NEXUS_SMOKE_REVIEWER_EMAIL"],
              let password = env["NEXUS_SMOKE_PASSWORD"] else { throw IdentityIssue.invalidCredentials }
        let player = FirebaseIdentityService(configuration: .emulator)
        let reviewer = FirebaseIdentityService(configuration: .emulator)
        let memberAPI = FirebaseCaseService(account: player)
        let reviewAPI = FirebaseCaseService(account: reviewer)
        let id = UUID()
        let user = try await player.register(email: playerMail, password: password)
        guard !user.isReviewer else { throw CaseServiceIssue.invalidResponse }
        player.signOut()
        let reopened = try await player.signIn(email: playerMail, password: password)
        guard user == reopened else { throw CaseServiceIssue.invalidResponse }
        print("PASS Auth register, sign out and authenticate the same account")
        try await player.requestPasswordReset(email: playerMail)
        try await player.requestPasswordReset(email: "unused-\(id.uuidString)@example.test")
        print("PASS Firebase Auth accepts password-reset requests for known and unknown addresses with a neutral result")
        try await memberAPI.submitReport(id: id, subject: "val-retake", reason: "Duplicate promotion",
                                         evidence: "Same message appeared twice in the test clip.")
        try await memberAPI.submitReport(id: id, subject: "val-retake", reason: "Duplicate promotion",
                                         evidence: "Same message appeared twice in the test clip.")
        let original = try await memberAPI.record(.reports, id: id.uuidString)
        guard original.owner == user.userID && original.status == "pending" else { throw CaseServiceIssue.invalidResponse }
        print("PASS Firestore creates and reads an owner-attributed report; idempotent retry")
        try await memberAPI.apply(displayName: "Test coach", game: "Rocket League", statement: "Practice rotations and recovery.")
        let application = try await memberAPI.record(.applications, id: user.userID)
        guard application.status == "pending" else { throw CaseServiceIssue.invalidResponse }
        let mod = try await reviewer.signIn(email: reviewerMail, password: password)
        guard mod.isReviewer else { throw CaseServiceIssue.denied }
        let queue = try await reviewAPI.queue(.reports)
        guard queue.records.contains(where: { $0.id == id.uuidString }) else { throw CaseServiceIssue.invalidResponse }
        try await reviewAPI.review(original, decision: "actioned", note: "Reviewed the duplicate promotion.")
        do {
            try await reviewAPI.review(original, decision: "dismissed", note: "Stale second attempt.")
            throw CaseServiceIssue.invalidResponse
        } catch CaseServiceIssue.conflict {} catch CaseServiceIssue.denied {}
        try await reviewAPI.review(application, decision: "approved", note: "Coaching statement reviewed.")
        player.signOut()
        _ = try await player.signIn(email: playerMail, password: password)
        let reviewed = try await memberAPI.record(.reports, id: id.uuidString)
        let approved = try await memberAPI.record(.applications, id: user.userID)
        guard reviewed.status == "actioned", approved.status == "approved", !approved.version.isEmpty,
              player.identity?.isReviewer == false else { throw CaseServiceIssue.invalidResponse }
        print("PASS Both reviewer decisions persist across owner sign-out/sign-in; stale review blocked")
        let outsider = FirebaseIdentityService()
        _ = try await outsider.register(email: "outsider-\(id.uuidString)@example.test", password: password)
        do {
            _ = try await FirebaseCaseService(account: outsider).record(.reports, id: id.uuidString)
            throw CaseServiceIssue.invalidResponse
        } catch CaseServiceIssue.denied {}
        print("PASS Firestore denies reading another user's report")
        let lounge = FirebaseLoungeService(account: player)
        let observer = FirebaseLoungeService(account: reviewer)
        let room = "swift-\(id.uuidString)"
        let empty = try await lounge.membership(room: room)
        guard empty.count == 0 else { throw CaseServiceIssue.invalidResponse }
        try await lounge.setJoined(true, room: room)
        let joined = try await lounge.membership(room: room)
        let seen = try await observer.membership(room: room)
        guard joined.count == 1, joined.joined, seen.count == 1, !seen.joined else { throw CaseServiceIssue.invalidResponse }
        try await lounge.setJoined(false, room: room)
        let left = try await observer.membership(room: room)
        guard left.count == 0 else { throw CaseServiceIssue.invalidResponse }
        print("PASS Realtime Database join, cross-account read and leave")
    }
}
