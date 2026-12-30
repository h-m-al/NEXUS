import Foundation
import Testing
@testable import NexusCommunityCore
@testable import NexusDiscoveryCore
@testable import NexusCoachingCore
@testable import NEXUSModerationCore
@testable import NexusPlatformCore

@Suite @MainActor
struct FutureJourneyTests {
    @Test func teammateDiscoveryAndMessageDeliveryReadTheSamePrivacyPreferences() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let privacy = DeviceSettingsRepository(directory: folder)
        let viewer = DeviceSettingsModel(persona: .player, repository: privacy)
        let peer = DeviceSettingsModel(persona: .coach, repository: privacy)
        let model = CommunityViewModel(personaID: "player", repository: LocalCommunityRepository(personaID: "player", directory: folder))
        let mailbox = LocalMailboxService(personaID: "player", fileURL: folder.appendingPathComponent("mail.json"), acceptsMessages: viewer.canReceive)
        peer.set(\.discoverable, false)
        peer.set(\.acceptsMessages, false)
        #expect(model.teammates(using: model.preferences, discoverable: viewer.showsTeammate).isEmpty)
        #expect(throws: SocialError.receivingUnavailable) { try mailbox.send("Practice?") }
        peer.set(\.discoverable, true)
        #expect(model.teammates(using: model.preferences, discoverable: viewer.showsTeammate).map(\.id) == ["coach"])
        #expect(throws: SocialError.receivingUnavailable) { try mailbox.send("Practice?") }
        peer.set(\.acceptsMessages, true)
        try mailbox.send("Practice?")
        let coach = LocalMailboxService(personaID: "coach", fileURL: folder.appendingPathComponent("mail.json"), acceptsMessages: peer.canReceive)
        #expect(try coach.thread().unreadCount == 1)
        try coach.markReceivedMessagesRead()
        #expect(try mailbox.thread().messages.first?.isRead == true)
    }

    @Test func sharedCommentReachesReviewerAndSurvivesSampleResetAndStaleReview() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let highlight = try #require(LocalHighlightRepository().fetchHighlights().first)
        let comments = folder.appendingPathComponent("comments.json")
        let discussion = LocalHighlightDiscussion(personaID: "coach", fileURL: comments)
        try discussion.post("Check this fictional comment", to: highlight.id)
        let player = LocalHighlightDiscussion(personaID: "player", fileURL: comments)
        let comment = try #require(player.comments(for: highlight.id).first)
        let repo = LocalModerationRepository(fileURL: folder.appendingPathComponent("reports.json"))
        let reviewer = ModerationViewModel(repository: repo, allowsReview: { true })
        reviewer.loadIfNeeded()
        let example = try #require(reviewer.reports.first { $0.status == .pending })
        try LocalReportIntake(repository: repo, currentPersona: { "player" }).submit(
            .init(kind: .comment, subjectID: comment.id.uuidString, reportedUser: comment.author.title,
                  reason: "Harassment", evidence: comment.body))
        #expect(reviewer.dismissReport(withID: example.id, reason: "Evidence assessed in the test fixture"))
        let reported = try #require(repo.loadReports().first { $0.subjectID == comment.id.uuidString })
        let second = ModerationViewModel(repository: repo, allowsReview: { true })
        second.loadIfNeeded()
        #expect(reviewer.warnPlayer(withID: reported.id, reason: "Evidence assessed in the test fixture"))
        #expect(!second.banPlayer(withID: reported.id, reason: "Evidence assessed in the test fixture"))
        #expect(second.resetSampleData())
        let audit = try #require(repo.loadReports().first { $0.id == reported.id })
        #expect(audit.status == .warned && audit.reviewedBy == "admin")
        #expect(audit.contentPreview == comment.body && audit.submittedBy == "player")
    }

    @Test func reportingAMessageSharesOnlyItsDisplayedExcerptWithModeration() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let mail = folder.appendingPathComponent("messages.json")
        let sender = LocalMailboxService(personaID: "coach", fileURL: mail)
        try sender.send("Unrelated private earlier message")
        try sender.send(String(repeating: "A", count: 410) + "Private tail")
        let received = try #require(LocalMailboxService(personaID: "player", fileURL: mail).thread().messages.last)
        let repo = LocalModerationRepository(fileURL: folder.appendingPathComponent("reports.json"))
        let request = received.reportRequest(reason: "Privacy concern")
        let intake = LocalReportIntake(repository: repo, currentPersona: { "player" })
        try intake.submit(request)
        let reviewer = ModerationViewModel(repository: repo, allowsReview: { true })
        reviewer.loadIfNeeded()
        reviewer.category = .messages
        reviewer.filter = .pending
        let evidence = try #require(reviewer.visibleReports.first)
        #expect(reviewer.visibleReports.count == 1 && evidence.evidenceKind == .message)
        #expect(evidence.reportedPlayer == "coach" && evidence.contentPreview == String(repeating: "A", count: 400))
        reviewer.category = .comments
        #expect(!reviewer.visibleReports.contains { $0.id == evidence.id })
        #expect(throws: ReportIntakeError.alreadyPending) { try intake.submit(request) }

        let legacy = ModerationReport(id: evidence.id, kind: .comment, reportedPlayer: "coach", reason: evidence.reason,
            contentPreview: evidence.contentPreview, reporterNote: "", priority: .normal, reportedAt: Date(),
            status: .pending, submittedBy: "player", subjectID: request.subjectID)
        try repo.saveReports([legacy])
        #expect(ModerationCategory.messages.includes(legacy))
        #expect(throws: ReportIntakeError.alreadyPending) { try intake.submit(request) }
    }

    @Test func approvedApplicationBecomesHonestDirectoryOnlyListing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repo = LocalCoachVerificationRepository(fileURL: folder.appendingPathComponent("applications.json"))
        let directory = ApprovedCoachDirectory(repository: repo)
        let reviewer = CoachVerificationViewModel(repository: repo, allowsReview: { true })
        reviewer.loadIfNeeded()
        let stale = CoachVerificationViewModel(repository: repo, allowsReview: { true })
        stale.loadIfNeeded()
        #expect(reviewer.approveApplication(withID: "NXC-1001", note: "Reviewed the submitted credentials"))
        #expect(!stale.rejectApplication(withID: "NXC-1001", reason: "Already reviewed"))
        let market = CoachingStudio(personaID: "player", fileURL: folder.appendingPathComponent("calendar.json"))
        let results = market.search("phantom", game: nil, preferences: .init(games: ["VALORANT"]), approved: try directory.listings())
        let entry = try #require(results.first)
        #expect(entry.match.score == 4 && entry.listing.reviewedApplication)
        #expect(entry.listing.hourlyFils == nil && market.starts(for: entry.id, minutes: 30).isEmpty)
    }
}
