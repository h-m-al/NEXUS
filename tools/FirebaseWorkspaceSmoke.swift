import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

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
        let targetLounge = FirebaseLoungeService(account: outsider)
        guard let target = outsider.identity?.userID else { throw IdentityIssue.signInAgain }
        try await targetLounge.setJoined(true, room: room)
        guard try await targetLounge.membership(room: room).joined else { throw CaseServiceIssue.invalidResponse }
        try await targetLounge.setJoined(false, room: room)
        print("PASS reported player could join and leave before the report")
        let complaint = UUID()
        try await memberAPI.submitReport(id: complaint, subject: room, reason: "Lounge abuse",
                                         evidence: "Disposable player report.", reportedUID: target)
        let pending = try await reviewAPI.reviewQueue(.reports, status: .pending)
        guard let item = pending.records.first(where: { $0.id == complaint.uuidString }),
              item.reportedUID == target, item.owner == user.userID,
              item.decisions(for: mod.userID).contains("suspended") else { throw CaseServiceIssue.invalidResponse }
        try await reviewAPI.review(item, decision: "suspended", note: "Suspend the reported player from lounges.")
        let receipt = try await memberAPI.record(.reports, id: complaint.uuidString)
        guard receipt.status == "suspended", receipt.reviewerUID == mod.userID, receipt.reportedUID == target,
              let end = receipt.suspensionEndsAt, receipt.reviewedAt != nil else { throw CaseServiceIssue.invalidResponse }
        print("PASS report from a separate player reached the moderator queue and the receipt recorded the seven-day suspension")
        do {
            try await targetLounge.setJoined(true, room: room)
            throw CaseServiceIssue.invalidResponse
        } catch let suspension as LoungeSuspension {
            guard abs(suspension.endsAt.timeIntervalSince(end)) < 0.002 else { throw CaseServiceIssue.invalidResponse }
        }
        try await lounge.setJoined(true, room: room)
        let after = try await targetLounge.membership(room: room)
        guard after.count == 1, !after.joined else { throw CaseServiceIssue.invalidResponse }
        print("PASS the same reported player was denied on rejoin with the recorded expiry, while the reporter could join")
        try await checkInterruptedReview(reporter: memberAPI, reviewer: reviewAPI, targetAccount: outsider,
                                         email: reviewerMail, password: password)
    }

    @MainActor static func checkInterruptedReview(reporter: FirebaseCaseService, reviewer: FirebaseCaseService,
                                                   targetAccount: FirebaseIdentityService, email: String, password: String) async throws {
        guard let target = targetAccount.identity?.userID else { throw IdentityIssue.signInAgain }
        // Drop only the RTDB reply after the emulator has accepted the write.
        let interruptedAccount = FirebaseIdentityService(configuration: .emulator) { request in
            guard request.url?.host == "127.0.0.1" else { throw CaseServiceIssue.invalidResponse }
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw CaseServiceIssue.invalidResponse }
            if request.httpMethod == "PUT", request.url?.port == 9000, http.statusCode == 200 {
                throw URLError(.networkConnectionLost)
            }
            return (data, http.statusCode)
        }
        _ = try await interruptedAccount.signIn(email: email, password: password)
        let id = UUID()
        try await reporter.submitReport(id: id, subject: "practice", reason: "Abuse", evidence: "Retry fixture", reportedUID: target)
        let interrupted = FirebaseCaseService(account: interruptedAccount)
        let item = try await interrupted.record(.reports, id: id.uuidString)
        do {
            try await interrupted.review(item, decision: "suspended", note: "Original decision")
            throw CaseServiceIssue.invalidResponse
        } catch IdentityIssue.unavailable {}
        let open = try await reviewer.record(.reports, id: id.uuidString)
        guard open.status == "pending", let deadline = open.suspensionEndsAt else { throw CaseServiceIssue.invalidResponse }
        try await reviewer.review(open, decision: "suspended", note: "Original decision")
        let saved = try await reporter.record(.reports, id: id.uuidString)
        guard saved.status == "suspended", saved.suspensionEndsAt == deadline,
              saved.reviewNote == "Original decision",
              let enforced = try await targetAccount.activeLoungeSuspensionEnd(for: target),
              abs(enforced.timeIntervalSince(deadline)) < 0.002 else { throw CaseServiceIssue.invalidResponse }
        print("PASS after an interrupted write the review stayed pending and retry completed it with the original deadline")
    }
}
