import Foundation
import Testing
@testable import NEXUSModerationCore
import NexusPlatformCore

@MainActor
private final class ReportFixture {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var role: String? = "player"
    var now = Date()
    var repo: LocalModerationRepository { LocalModerationRepository(fileURL: url) }

    func history(_ owner: String) -> PersonalReports {
        let intake = LocalReportIntake(repository: repo, currentPersona: { self.role }, now: { self.now })
        return PersonalReports(intake: intake, owner: owner)
    }

    func admin() -> ModerationViewModel {
        let model = ModerationViewModel(repository: repo, allowsReview: { self.role == "admin" }, now: { self.now })
        model.loadIfNeeded()
        return model
    }

    func request(_ kind: NexusReportRequest.Kind = .clip, key: String = "rl-backboard",
                 evidence: String = "Replay of the second touch") -> NexusReportRequest {
        NexusReportRequest(kind: kind, subjectID: key, reportedUser: "PRIVATE_TARGET",
                           reason: "Spam", evidence: evidence)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: url) }
}

@MainActor
struct PersonalReportTests {
    @Test func samplesAreNotPersonalHistoryAndInvalidSessionsAreDenied() throws {
        let f = ReportFixture()
        defer { f.cleanUp() }
        let player = f.history("player")
        #expect(try player.receipts().isEmpty)
        #expect(try player.receipt(id: "NXR-1043") == nil)
        #expect(try player.receipt(id: "unknown") == nil)
        #expect(f.admin().reports.isEmpty)
        for value in ["admin", "coach", "unknown", nil] {
            f.role = value
            #expect(throws: ReportIntakeError.self) { try player.receipts() }
            #expect(throws: ReportIntakeError.self) { try player.submit(f.request()) }
            if value != "coach" {
                #expect(throws: ReportIntakeError.self) { try f.history(value ?? "").receipts() }
            }
        }
    }

    @Test func directLinkMatchesSavedPendingReceiptAndDoesNotDuplicate() throws {
        let f = ReportFixture()
        defer { f.cleanUp() }
        let h = f.history("player")
        let link = try h.submit(f.request())
        let receipt = try #require(try link.history.receipt(id: link.id))
        #expect(receipt.id.hasPrefix("NXR-") && receipt.catalogID == "rl-backboard")
        #expect(receipt.status == .pending && receipt.category == .clip && receipt.reason == "Spam")
        #expect(receipt.content == "Replay of the second touch" && receipt.submittedAt == f.now)
        #expect(receipt.reviewedAt == nil && receipt.explanation == nil)
        #expect(throws: ReportIntakeError.self) { try h.submit(f.request()) }
        #expect(try f.history("player").receipts() == [receipt])
        f.now.addTimeInterval(60)
        let next = try h.submit(f.request(.comment, key: "comment-2", evidence: "Reported public comment"))
        #expect(try h.receipts().map(\.id) == [next.id, link.id])
        #expect(try h.receipt(id: next.id)?.catalogID == nil)
    }

    @Test func sameSubjectDifferentPeopleAndOldLinksRemainPrivate() throws {
        let f = ReportFixture()
        defer { f.cleanUp() }
        let first = try f.history("player").submit(f.request())
        f.role = "coach"
        let coach = f.history("coach")
        #expect(try coach.receipts().isEmpty)
        #expect(throws: ReportIntakeError.self) { try first.history.receipt(id: first.id) }
        #expect(try coach.receipt(id: first.id) == nil)
        let second = try coach.submit(f.request())
        #expect(try coach.receipts().map(\.id) == [second.id])
        f.role = "player"
        #expect(try first.history.receipt(id: second.id) == nil)
        #expect(try first.history.receipts().map(\.id) == [first.id])
        f.role = nil
        #expect(throws: ReportIntakeError.self) { try first.history.receipt(id: first.id) }
    }

    @Test func allAdminOutcomesSurviveReopeningWithoutStaffOrTargetInformation() throws {
        for decision in [ReportStatus.dismissed, .warned, .suspended, .banned] {
            let f = ReportFixture()
            defer { f.cleanUp() }
            let link = try f.history("player").submit(f.request())
            f.role = "admin"
            let moderator = f.admin()
            let publicNote: ReporterExplanation = decision == .dismissed ? .insufficientContext : .conduct
            let privateNote = "PRIVATE_STAFF_ONLY decision on the reported account"
            f.now.addTimeInterval(120)
            let saved = moderator.reviewReport(withID: link.id, decision: decision,
                                              reason: privateNote, reporterExplanation: publicNote)
            #expect(saved)
            #expect(moderator.report(withID: link.id)?.decisionReason == privateNote)
            #expect(!moderator.reviewReport(withID: link.id, decision: .dismissed, reason: privateNote))
            #expect(moderator.resetSampleData())
            #expect(throws: ReportIntakeError.self) { try link.history.receipts() }
            f.role = "player"
            let fresh = f.history("player")
            let receipt = try #require(try fresh.receipt(id: link.id))
            #expect(receipt.status == (decision == .dismissed ? .dismissed : .reviewed))
            #expect(receipt.reviewedAt == f.now && receipt.explanation == publicNote.message)
            #expect(try fresh.receipts() == [receipt])
            let projection = String(reflecting: receipt)
            #expect(!projection.contains("PRIVATE_") && !projection.contains("reviewedBy"))
            #expect(!projection.contains("reporterNote") && !projection.contains("decisionReason"))
            #expect(!projection.contains("banned") && !projection.contains("suspended"))
            #expect(!moderator.dismissReport(withID: link.id, reason: privateNote))
            #expect(moderator.reports.isEmpty)
        }
    }

    @Test func mismatchedExplanationIsRejectedAndPrivateHistoryIsNotBackfilled() throws {
        let f = ReportFixture()
        defer { f.cleanUp() }
        let link = try f.history("player").submit(f.request())
        f.role = "admin"
        let moderator = f.admin()
        #expect(!moderator.reviewReport(withID: link.id, decision: .dismissed, reason: "Private details",
                                        reporterExplanation: .safety))
        #expect(moderator.report(withID: link.id)?.status == .pending)
        #expect(moderator.dismissReport(withID: link.id, reason: "Confidential prior decision."))
        f.role = "player"
        let receipt = try #require(try f.history("player").receipt(id: link.id))
        #expect(receipt.status == .dismissed && receipt.explanation == nil)
        #expect(receipt.displayExplanation.contains("without action"))
        #expect(!receipt.displayExplanation.lowercased().contains("duplicate"))
        #expect(!String(reflecting: receipt).contains("Confidential"))
    }

    @Test func duplicateWordingRequiresExplicitSelectionForTheSameReceipt() throws {
        for option in ReporterExplanation.choices(for: .dismissed) {
            let f = ReportFixture()
            defer { f.cleanUp() }
            let link = try f.history("player").submit(f.request())
            f.role = "admin"
            let admin = f.admin()
            #expect(admin.reviewReport(withID: link.id, decision: .dismissed,
                                       reason: "Confidential context", reporterExplanation: option))
            f.role = "player"
            let result = try #require(try f.history("player").receipt(id: link.id))
            #expect(result.displayExplanation == option.message)
            #expect(result.displayExplanation.contains("duplicate") == (option == .duplicate))
            #expect(!result.displayExplanation.contains("Confidential"))
        }
    }

    @Test func messageAndLegacyMessageTextAreNeverCopiedIntoHistory() throws {
        let f = ReportFixture()
        defer { f.cleanUp() }
        let h = f.history("player")
        for kind in [NexusReportRequest.Kind.message, .comment] {
            let id = "dm-" + UUID().uuidString
            let link = try h.submit(f.request(kind, key: id, evidence: "PRIVATE_MESSAGE"))
            let receipt = try #require(try h.receipt(id: link.id))
            #expect(receipt.category == .message && receipt.catalogID == nil)
            #expect(!String(reflecting: receipt).contains("PRIVATE_"))
            #expect(try f.repo.loadReports().first { $0.id == link.id }?.contentPreview == "PRIVATE_MESSAGE")
        }
    }

    @Test func unreadableHistoryIsNotReplacedAndFailedSubmissionHasNoReceipt() throws {
        let f = ReportFixture()
        defer { f.cleanUp() }
        let bytes = Data("broken".utf8)
        try bytes.write(to: f.url)
        let h = f.history("player")
        #expect(throws: DecodingError.self) { try h.receipts() }
        #expect(throws: DecodingError.self) { try h.submit(f.request()) }
        #expect(try Data(contentsOf: f.url) == bytes)
    }

    @Test func publicExplanationAndExistingBanConfirmationAreBothRequired() {
        var draft = PersonalDecisionRequest(reportID: "test", decision: .banned, title: "Ban account",
                                             effect: "Demo", reason: "Private explanation")
        #expect(!draft.canConfirm)
        draft.message = .safety
        #expect(!draft.canConfirm)
        draft.banPhrase = "ban"
        #expect(!draft.canConfirm)
        draft.banPhrase = "BAN"
        #expect(draft.canConfirm)
        draft.message = .duplicate
        #expect(!draft.canConfirm)
        draft.message = nil
        #expect(!draft.canConfirm)
    }

    @Test func vortexGetsUniqueReferenceAndOldDecisionsStayIntact() throws {
        let f = ReportFixture()
        defer { f.cleanUp() }
        let repo = LocalCoachVerificationRepository(fileURL: f.url)
        let initial = try repo.loadApplications()
        let item = try #require(initial.first { $0.displayName == "Vortex" })
        #expect(item.id == "NXC-1002" && Set(initial.map(\.id)).count == initial.count)
        let admin = CoachVerificationViewModel(repository: repo)
        admin.loadIfNeeded()
        #expect(admin.rejectApplication(withID: item.id, reason: "Please include coaching experience."))
        let expected = try repo.loadApplications()
        let archive = try String(contentsOf: f.url, encoding: .utf8)
        try archive.replacingOccurrences(of: "NXC-1002", with: "Vortex").write(to: f.url, atomically: true, encoding: .utf8)
        let reloaded = try repo.loadApplications()
        #expect(reloaded == expected)
        try repo.saveApplications(reloaded)
        #expect(try repo.loadApplications() == expected)
        #expect(admin.resetSampleData())
        #expect(try repo.loadApplications().filter { $0.displayName == "Vortex" }.map(\.id) == ["NXC-1002"])
    }
}
