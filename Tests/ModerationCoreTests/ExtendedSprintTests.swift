import Foundation
import Testing
@testable import NEXUSModerationCore

private enum ForcedFailure: Error { case save, load }

@MainActor
private final class CoachMemoryRepository: CoachVerificationRepository {
    var stored: [CoachApplication]
    var failSave = false
    var failLoad = false
    var saves = 0
    init(_ stored: [CoachApplication]) { self.stored = stored }
    func loadApplications() throws -> [CoachApplication] {
        if failLoad { throw ForcedFailure.load }
        return stored
    }
    func saveApplications(_ applications: [CoachApplication]) throws {
        if failSave { throw ForcedFailure.save }
        stored = applications
        saves += 1
    }
}

@MainActor
struct ExtendedModerationTests {
    @Test func allFourDecisionsPersistAndReload() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("reports.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let repo = LocalModerationRepository(fileURL: url)
        let model = ModerationViewModel(repository: repo)
        model.loadIfNeeded()
        let decisions: [ReportStatus] = [.warned, .suspended, .banned, .dismissed]
        let ids = ["NXR-1042", "NXR-1043", "NXR-1044", "NXR-1045"]
        for (id, decision) in zip(ids, decisions) {
            #expect(model.reviewReport(withID: id, decision: decision, reason: "Evidence assessed in the test fixture"))
            #expect(model.report(withID: id)?.reviewedAt != nil)
        }
        let reopened = ModerationViewModel(repository: LocalModerationRepository(fileURL: url))
        reopened.loadIfNeeded()
        for (id, decision) in zip(ids, decisions) {
            #expect(reopened.report(withID: id)?.status == decision)
        }
        #expect(reopened.reports == model.reports)
        #expect(reopened.pendingCount == 0)
        #expect(reopened.highPriorityCount == 0)
        #expect(reopened.reviewedCount == 5)
        reopened.filter = .reviewed
        #expect(reopened.visibleReports.count == 5)
        reopened.filter = .dismissed
        #expect(reopened.visibleReports.count == 2)
    }

    @Test func pendingDecisionRejectedAndNoDuplicateReview() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("reports.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = ModerationViewModel(repository: LocalModerationRepository(fileURL: url))
        model.loadIfNeeded()
        let original = model.reports
        #expect(!model.reviewReport(withID: "NXR-1042", decision: .pending, reason: "Evidence assessed in the test fixture"))
        #expect(model.reports == original)
        #expect(model.warnPlayer(withID: "NXR-1042", reason: "Evidence assessed in the test fixture"))
        let reviewed = model.reports
        #expect(!model.banPlayer(withID: "NXR-1042", reason: "Evidence assessed in the test fixture"))
        #expect(model.reports == reviewed)
    }

    @Test func reviewedFilterAndStatusSearch() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("reports.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = ModerationViewModel(repository: LocalModerationRepository(fileURL: url))
        model.loadIfNeeded()
        #expect(model.suspendPlayer(withID: "NXR-1042", reason: "Evidence assessed in the test fixture"))
        model.filter = .reviewed
        model.searchText = "  SUSPENSION "
        #expect(model.visibleReports.map(\.id) == ["NXR-1042"])
        model.filter = .pending
        #expect(model.visibleReports.isEmpty)
    }
}

@MainActor
struct CoachVerificationTests {
    private let date = Date(timeIntervalSince1970: 1_796_000_000)
    private func makeModel() -> (CoachVerificationViewModel, CoachMemoryRepository) {
        let date = self.date
        let repo = CoachMemoryRepository(CoachVerificationSampleData.applications(referenceDate: date))
        let model = CoachVerificationViewModel(repository: repo, now: { date })
        model.loadIfNeeded()
        return (model, repo)
    }

    @Test func initialCounts() {
        let (model, _) = makeModel()
        #expect(model.hasLoaded)
        #expect(model.totalCount == 4)
        #expect(model.pendingCount == 3)
        #expect(model.approvedCount == 1)
        #expect(model.rejectedCount == 0)
        #expect(CoachVerificationFilter.allCases == [.all, .pending, .approved, .rejected])
        #expect(model.filter == .all && model.visibleApplications.count == 4)
        model.filter = .pending
        #expect(model.visibleApplications.count == 3)
    }
    @Test func approvalChangesOnlySelectedApplication() {
        let (model, repo) = makeModel()
        let original = model.applications.filter { $0.id != "NXC-1001" }
        #expect(model.approveApplication(withID: "NXC-1001", note: "Reviewed the submitted credentials"))
        #expect(model.application(withID: "NXC-1001")?.status == .approved)
        #expect(model.application(withID: "NXC-1001")?.reviewedAt == date)
        #expect(model.applications.filter { $0.id != "NXC-1001" } == original)
        #expect(repo.stored == model.applications)
        #expect(model.pendingCount == 2)
        #expect(model.approvedCount == 2)
    }
    @Test func rejectionRequiresNonblankReason() {
        let (model, repo) = makeModel()
        let original = model.applications
        #expect(!model.rejectApplication(withID: "NXC-1003", reason: " \n "))
        #expect(model.applications == original)
        #expect(repo.saves == 0)
        #expect(model.errorMessage != nil)
        #expect(model.rejectApplication(withID: "NXC-1003", reason: "  Insufficient credentials  "))
        #expect(model.application(withID: "NXC-1003")?.reviewNote == "Insufficient credentials")
        #expect(model.rejectedCount == 1)
    }
    @Test func duplicateAndUnknownReviewRejected() {
        let (model, repo) = makeModel()
        #expect(!model.approveApplication(withID: "NXC-1004", note: "Reviewed the submitted credentials"))
        #expect(!model.approveApplication(withID: "MISSING", note: "Reviewed the submitted credentials"))
        #expect(repo.saves == 0)
        #expect(model.approveApplication(withID: "NXC-1001", note: "Reviewed the submitted credentials"))
        #expect(!model.rejectApplication(withID: "NXC-1001", reason: "Second decision"))
        #expect(repo.saves == 1)
    }
    @Test func pendingAndUnloadedDecisionsRejected() {
        let (model, repo) = makeModel()
        #expect(!model.reviewApplication(withID: "NXC-1001", decision: .pending, note: "Reviewed the submitted credentials"))
        let unloaded = CoachVerificationViewModel(repository: repo)
        #expect(!unloaded.approveApplication(withID: "NXC-1001", note: "Reviewed the submitted credentials"))
        #expect(repo.saves == 0)
    }
    @Test func searchAndStatusFilter() {
        let (model, _) = makeModel()
        model.filter = .pending
        model.searchText = " VALORANT "
        #expect(model.visibleApplications.map(\.id) == ["NXC-1001"])
        #expect(model.approveApplication(withID: "NXC-1001", note: "Reviewed the submitted credentials"))
        #expect(model.visibleApplications.isEmpty)
        model.filter = .approved
        #expect(model.visibleApplications.map(\.id) == ["NXC-1001"])
        model.searchText = ""
        #expect(model.visibleApplications.count == 2)
    }
    @Test func failedSaveLeavesStateUnchanged() {
        let (model, repo) = makeModel()
        let original = model.applications
        repo.failSave = true
        #expect(!model.approveApplication(withID: "NXC-1001", note: "Reviewed the submitted credentials"))
        #expect(model.applications == original)
        #expect(repo.stored == original)
        #expect(model.feedbackMessage == nil)
        #expect(model.errorMessage != nil)
    }
    @Test func failedLoadCanRetry() {
        let repo = CoachMemoryRepository(CoachVerificationSampleData.applications())
        repo.failLoad = true
        let model = CoachVerificationViewModel(repository: repo)
        model.loadIfNeeded()
        #expect(model.loadFailed)
        #expect(!model.hasLoaded)
        #expect(model.applications.isEmpty)
        repo.failLoad = false
        model.loadIfNeeded()
        #expect(model.hasLoaded)
        #expect(!model.loadFailed)
        #expect(model.errorMessage == nil)
    }
    @Test func resetRestoresSamplesAndFilters() {
        let (model, _) = makeModel()
        #expect(model.approveApplication(withID: "NXC-1001", note: "Reviewed the submitted credentials"))
        model.searchText = "test"
        model.filter = .approved
        #expect(model.resetSampleData())
        #expect(model.pendingCount == 3)
        #expect(model.approvedCount == 1)
        #expect(model.filter == .all)
        #expect(model.searchText.isEmpty)
    }
    @Test func rejectReviewBeforeSubmission() {
        let (model, repo) = makeModel()
        let tooEarly = date.addingTimeInterval(-86_400)
        let earlyModel = CoachVerificationViewModel(repository: repo, now: { tooEarly })
        earlyModel.loadIfNeeded()
        #expect(!earlyModel.approveApplication(withID: "NXC-1001", note: "Reviewed the submitted credentials"))
        #expect(earlyModel.applications == model.applications)
        #expect(repo.saves == 0)
    }
    @Test func approvalAndRejectionSurviveReload() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("coach.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = CoachVerificationViewModel(repository: LocalCoachVerificationRepository(fileURL: url))
        model.loadIfNeeded()
        #expect(model.approveApplication(withID: "NXC-1001", note: "Reviewed the submitted credentials"))
        #expect(model.rejectApplication(withID: "NXC-1003", reason: "Missing evidence"))
        let reopened = CoachVerificationViewModel(repository: LocalCoachVerificationRepository(fileURL: url))
        reopened.loadIfNeeded()
        #expect(reopened.applications == model.applications)
        #expect(reopened.application(withID: "NXC-1003")?.reviewNote == "Missing evidence")
    }
    @Test func corruptedArchiveNotOverwritten() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("coach.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bad = Data("bad JSON".utf8)
        try bad.write(to: url)
        let repo = LocalCoachVerificationRepository(fileURL: url)
        #expect(throws: (any Error).self) { try repo.loadApplications() }
        #expect(try Data(contentsOf: url) == bad)
    }
    @Test func duplicateIDsAndInvalidDatesRejected() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("coach.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let repo = LocalCoachVerificationRepository(fileURL: url)
        let original = try repo.loadApplications()
        #expect(throws: CoachVerificationStorageError.self) { try repo.saveApplications(original + [original[0]]) }
        var invalid = original
        invalid[0].status = .approved
        invalid[0].reviewedAt = nil
        #expect(throws: CoachVerificationStorageError.self) { try repo.saveApplications(invalid) }
        #expect(try repo.loadApplications() == original)
    }
}
