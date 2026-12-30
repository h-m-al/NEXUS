import Foundation
import Testing
@testable import NEXUSModerationCore
import NexusPlatformCore

@Suite @MainActor
struct FutureReviewTests {
    @Test func reportFlowsFromPlayerToAdminAndPersistsReviewer() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = LocalModerationRepository(fileURL: folder.appendingPathComponent("reports.json"))
        var role: String? = "player"
        let intake = LocalReportIntake(repository: repository, currentPersona: { role })
        let request = NexusReportRequest(kind: .comment, subjectID: "m-123", reportedUser: "coach", reason: "Abuse", evidence: "Fictional evidence")
        try intake.submit(request)
        #expect(throws: ReportIntakeError.self) { try intake.submit(request) }
        let vm = ModerationViewModel(repository: repository, allowsReview: { role == "admin" })
        vm.loadIfNeeded()
        #expect(vm.reports.isEmpty)
        #expect(!vm.resetSampleData())
        role = "admin"
        vm.loadIfNeeded()
        let report = try #require(vm.reports.first { $0.subjectID == request.subjectID })
        #expect(report.submittedBy == "player")
        #expect(vm.warnPlayer(withID: report.id, reason: "Evidence assessed in the test fixture"))
        #expect(try repository.loadReports().first { $0.id == report.id }?.reviewedBy == "admin")
        role = nil
        #expect(!vm.resetSampleData())
        #expect(vm.reports.isEmpty)
        #expect(throws: ReportIntakeError.self) { try intake.submit(request) }
    }

    @Test func resetRechecksUnreadableArchiveAndKeepsRecoveredSubmissions() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("reports.json")
        let repo = LocalModerationRepository(fileURL: url)
        let newer = Data(#"{"schemaVersion":12,"reports":[]}"#.utf8)
        try newer.write(to: url)
        let reviewer = ModerationViewModel(repository: repo, allowsReview: { true })
        reviewer.loadIfNeeded()
        #expect(reviewer.loadFailed)
        #expect(!reviewer.resetSampleData())
        #expect(try Data(contentsOf: url) == newer)

        // A different scene recovers the archive before the old reset dialog is confirmed.
        try repo.saveReports([])
        try LocalReportIntake(repository: repo, currentPersona: { "coach" }).submit(
            .init(kind: .clip, subjectID: "clip-restored", reportedUser: "creator", reason: "Spam", evidence: "Review this fixture"))
        #expect(reviewer.resetSampleData())
        #expect(try repo.loadReports().contains { $0.subjectID == "clip-restored" })
    }

    @Test func verificationResetPreservesUnknownSchemaAndIndependentApplicants() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("applications.json")
        let newer = Data(#"{"schemaVersion":12,"applications":[]}"#.utf8)
        try newer.write(to: url)
        let repo = LocalCoachVerificationRepository(fileURL: url)
        let reviewer = CoachVerificationViewModel(repository: repo, allowsReview: { true })
        reviewer.loadIfNeeded()
        #expect(!reviewer.resetSampleData())
        #expect(try Data(contentsOf: url) == newer)
        let application = CoachApplication(id: "local-extra", displayName: "Local coach", username: "@local", game: "Valorant",
            rank: "Gold", yearsOfExperience: 2, biography: "Fixture", credentials: "Fixture", submittedAt: Date(), status: .pending)
        try repo.saveApplications([application])
        #expect(reviewer.resetSampleData())
        #expect(try repo.loadApplications().contains(application))
    }

    @Test func unauthorizedCoachReviewCannotChangeDirectory() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repo = LocalCoachVerificationRepository(fileURL: folder.appendingPathComponent("coaches.json"))
        var allowed = false
        let vm = CoachVerificationViewModel(repository: repo, allowsReview: { allowed })
        let directory = ApprovedCoachDirectory(repository: repo)
        let before = try directory.listings()
        #expect(!vm.approveApplication(withID: "NXC-1001", note: "Reviewed the submitted credentials"))
        #expect(try directory.listings() == before)
        allowed = true
        vm.loadIfNeeded()
        #expect(vm.approveApplication(withID: "NXC-1001", note: "Reviewed the submitted credentials"))
        #expect(try directory.listings()["phantom"] == "Valorant")
        #expect(try repo.loadApplications().first { $0.id == "NXC-1001" }?.reviewedBy == "admin")
    }
}
