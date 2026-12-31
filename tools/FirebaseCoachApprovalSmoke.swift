import Foundation

@main
struct FirebaseCoachApprovalSmoke {
    struct Failure: Error { let message: String }
    @MainActor static func main() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let email = env["NEXUS_APPLICANT_EMAIL"], let reviewerEmail = env["NEXUS_REVIEWER_EMAIL"],
              let password = env["NEXUS_APPLICANT_PASSWORD"], let reviewerPassword = env["NEXUS_REVIEWER_PASSWORD"] else {
            throw Failure(message: "Missing emulator fixture accounts")
        }
        let player = FirebaseIdentityService(configuration: .emulator)
        let moderator = FirebaseIdentityService(configuration: .emulator)
        let original = try await player.signIn(email: email, password: password)
        let reviewer = try await moderator.signIn(email: reviewerEmail, password: reviewerPassword)
        guard !original.isCoach, !original.isReviewer, reviewer.isReviewer,
              FirebaseWorkspaceNavigation(account: original).selected == .reels else { throw Failure(message: "Unexpected initial roles") }
        let application = FirebaseCaseService(account: player), desk = FirebaseCaseService(account: moderator)
        try await application.apply(displayName: "Recovery coach", game: "Rocket League", statement: "I teach replay reviews.")
        let pending = try await desk.record(.applications, id: original.userID)
        guard pending.status == "pending", pending.owner == original.userID else { throw Failure(message: "Application missing from moderator workspace") }
        print("PASS Ordinary player submits a pending application through the connected app service")
        _ = try await desk.review(pending, decision: "approved", note: "Verified the coaching submission.", staffContext: "Independent coach criteria checked in the local fixture.")
        guard try await application.record(.applications, id: original.userID).status == "approved" else { throw Failure(message: "Missing approved receipt") }
        for _ in 0..<40 {
            if try await player.refreshRoles().isCoach { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        guard player.identity?.isCoach == true else { throw Failure(message: "Approved player never received coach access") }
        print("PASS Independent moderator approval automatically grants the coach role; the existing session can refresh it")
        player.signOut()
        let back = try await player.signIn(email: email, password: password)
        let navigation = FirebaseWorkspaceNavigation(account: back)
        guard back.userID == original.userID, back.isCoach, !back.isReviewer,
              navigation.selected == .coaching && navigation.page == .sessions else { throw Failure(message: "Approved applicant did not return to Studio") }
        let bookings = FirebaseBookingService(account: player)
        let listing = try await bookings.coach(id: back.userID)
        guard listing.name == "Recovery coach", listing.game == "Rocket League" else { throw Failure(message: "Approved listing is missing") }
        try await bookings.publish(start: Date(timeIntervalSince1970: ceil(Date.now.addingTimeInterval(86400).timeIntervalSince1970 / 900) * 900), minutes: 30)
        print("PASS Fresh sign-in selects Studio and the newly verified coach can publish an opening")
    }
}
