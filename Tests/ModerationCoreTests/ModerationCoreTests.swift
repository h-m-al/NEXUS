import Foundation
import Testing
@testable import NEXUSModerationCore

private enum SimulatedFailure: Error { case unavailable }

@MainActor
private final class MemoryRepository: ModerationRepository {
    var stored: [ModerationReport]
    var loadCount = 0
    var saveCount = 0
    var failLoad = false
    var failSave = false

    init(reports: [ModerationReport] = ModerationSampleData.reports()) {
        stored = reports
    }

    func loadReports() throws -> [ModerationReport] {
        loadCount += 1
        if failLoad { throw SimulatedFailure.unavailable }
        return stored
    }

    func saveReports(_ reports: [ModerationReport]) throws {
        if failSave { throw SimulatedFailure.unavailable }
        saveCount += 1
        stored = reports
    }
}

@MainActor
struct ModerationViewModelTests {
    private let fixedDate = Date(timeIntervalSince1970: 1_796_000_000)

    private func makeModel() -> (ModerationViewModel, MemoryRepository) {
        let date = fixedDate
        let repo = MemoryRepository(reports: ModerationSampleData.reports(referenceDate: date))
        let model = ModerationViewModel(repository: repo, now: { date })
        model.loadIfNeeded()
        return (model, repo)
    }

    @Test func initialCountsAndDefaultFilter() {
        let (model, _) = makeModel()
        #expect(model.hasLoaded)
        #expect(model.reports.count == 5)
        #expect(model.pendingCount == 4)
        #expect(model.highPriorityCount == 2)
        #expect(ReportFilter.allCases == [.all, .pending, .reviewed, .dismissed])
        #expect(model.filter == .all && model.visibleReports.count == 5)
        model.filter = .pending
        #expect(model.visibleReports.count == 4)
    }

    @Test func repeatedLoadDoesNotResetChanges() {
        let (model, repo) = makeModel()
        #expect(model.dismissReport(withID: "NXR-1042", reason: "Evidence assessed in the test fixture"))
        model.loadIfNeeded()
        #expect(repo.loadCount == 1)
        #expect(model.report(withID: "NXR-1042")?.status == .dismissed)
    }

    @Test func dismissedAndAllFilters() {
        let (model, _) = makeModel()
        model.filter = .dismissed
        #expect(model.visibleReports.map(\.id) == ["NXR-1041"])
        model.filter = .all
        #expect(model.visibleReports.count == 5)
    }

    @Test func searchTrimsWhitespaceAndIgnoresCase() {
        let (model, _) = makeModel()
        model.searchText = "  HARASSMENT\n"
        #expect(model.visibleReports.map(\.id) == ["NXR-1042"])
        model.searchText = "@DEMO_PLAYER02"
        #expect(model.visibleReports.map(\.id) == ["NXR-1043"])
        model.searchText = "nxr-1044"
        #expect(model.visibleReports.map(\.id) == ["NXR-1044"])
    }

    @Test func searchCombinesWithStatus() {
        let (model, _) = makeModel()
        model.filter = .pending
        model.searchText = "NXR-1041"
        #expect(model.visibleReports.isEmpty)
        model.filter = .all
        #expect(model.visibleReports.map(\.id) == ["NXR-1041"])
    }

    @Test func dismissalChangesOnlySelectedReportAndPersistsDate() {
        let (model, repo) = makeModel()
        let original = model.reports
        #expect(model.dismissReport(withID: "NXR-1042", reason: "Evidence assessed in the test fixture"))
        #expect(model.report(withID: "NXR-1042")?.status == .dismissed)
        #expect(model.report(withID: "NXR-1042")?.reviewedAt == fixedDate)
        #expect(model.reports.filter { $0.id != "NXR-1042" }
            == original.filter { $0.id != "NXR-1042" })
        #expect(repo.stored == model.reports)
        #expect(repo.saveCount == 1)
        #expect(model.pendingCount == 3)
        #expect(model.highPriorityCount == 1)
        #expect(model.feedbackMessage != nil)
    }

    @Test func dismissedReportCannotBeDismissedTwice() {
        let (model, repo) = makeModel()
        #expect(model.dismissReport(withID: "NXR-1042", reason: "Evidence assessed in the test fixture"))
        let afterFirst = model.reports
        #expect(!model.dismissReport(withID: "NXR-1042", reason: "Evidence assessed in the test fixture"))
        #expect(model.reports == afterFirst)
        #expect(repo.saveCount == 1)
        #expect(model.errorMessage != nil)
    }

    @Test func unknownReportIsRejected() {
        let (model, repo) = makeModel()
        let original = model.reports
        #expect(!model.dismissReport(withID: "UNKNOWN", reason: "Evidence assessed in the test fixture"))
        #expect(model.reports == original)
        #expect(repo.saveCount == 0)
        #expect(model.errorMessage != nil)
    }

    @Test func dismissalBeforeLoadIsRejected() {
        let repo = MemoryRepository()
        let model = ModerationViewModel(repository: repo)
        #expect(!model.dismissReport(withID: "NXR-1042", reason: "Evidence assessed in the test fixture"))
        #expect(repo.saveCount == 0)
        #expect(!model.hasLoaded)
    }

    @Test func failedSaveKeepsReportPendingAndNoSuccessFeedback() {
        let (model, repo) = makeModel()
        let original = model.reports
        repo.failSave = true
        #expect(!model.dismissReport(withID: "NXR-1042", reason: "Evidence assessed in the test fixture"))
        #expect(model.reports == original)
        #expect(repo.stored == original)
        #expect(model.feedbackMessage == nil)
        #expect(model.errorMessage != nil)
    }

    @Test func failedLoadDoesNotCreateOrOverwriteReportsAndCanRetry() {
        let repo = MemoryRepository()
        repo.failLoad = true
        let model = ModerationViewModel(repository: repo)
        model.loadIfNeeded()
        #expect(!model.hasLoaded)
        #expect(model.loadFailed)
        #expect(model.reports.isEmpty)
        #expect(repo.saveCount == 0)
        #expect(model.errorMessage != nil)
        repo.failLoad = false
        model.loadIfNeeded()
        #expect(model.hasLoaded)
        #expect(!model.loadFailed)
        #expect(model.pendingCount == 4)
        #expect(model.errorMessage == nil)
    }

    @Test func resetRestoresSamplesAndClearsFilters() {
        let (model, repo) = makeModel()
        #expect(model.dismissReport(withID: "NXR-1042", reason: "Evidence assessed in the test fixture"))
        model.filter = .dismissed
        model.searchText = "player"
        #expect(model.resetSampleData())
        #expect(model.pendingCount == 4)
        #expect(model.reports.count == 5)
        #expect(model.filter == .all)
        #expect(model.searchText.isEmpty)
        #expect(repo.stored == model.reports)
    }

    @Test func failedResetKeepsExistingState() {
        let (model, repo) = makeModel()
        #expect(model.dismissReport(withID: "NXR-1042", reason: "Evidence assessed in the test fixture"))
        let original = model.reports
        model.filter = .dismissed
        repo.failSave = true
        #expect(!model.resetSampleData())
        #expect(model.reports == original)
        #expect(model.filter == .dismissed)
    }

    @Test func inspectingRecordsHasNoSideEffects() {
        // UI cancellation still needs simulator testing. This verifies only that
        // reading a report or displaying filtered data does not save any decision.
        let (model, repo) = makeModel()
        let original = model.reports
        _ = model.report(withID: "NXR-1042")
        _ = model.visibleReports
        #expect(model.reports == original)
        #expect(repo.saveCount == 0)
    }

    @Test func allDismissedLeavesEmptyPendingList() {
        let (model, _) = makeModel()
        model.filter = .pending
        let ids = model.visibleReports.map(\.id)
        for id in ids { #expect(model.dismissReport(withID: id, reason: "Evidence assessed in the test fixture")) }
        #expect(model.pendingCount == 0)
        #expect(model.highPriorityCount == 0)
        #expect(model.visibleReports.isEmpty)
        model.filter = .dismissed
        #expect(model.visibleReports.count == 5)
    }

    @Test func unmatchedSearchAndMissingDetailAreSafe() {
        let (model, _) = makeModel()
        model.searchText = "no-such-report"
        #expect(model.visibleReports.isEmpty)
        #expect(model.report(withID: "no-such-report") == nil)
    }

    @Test func equalDatesUseStableIDOrdering() {
        var samples = ModerationSampleData.reports(referenceDate: fixedDate)
        let first = samples[0]
        samples.append(ModerationReport(
            id: "NXR-1040", kind: .comment, reportedPlayer: "@demo",
            reason: "Test ordering", contentPreview: "Sample", reporterNote: "Sample",
            priority: .normal, reportedAt: first.reportedAt, status: .pending
        ))
        let model = ModerationViewModel(repository: MemoryRepository(reports: samples))
        model.loadIfNeeded()
        #expect(Array(model.visibleReports.prefix(2)).map(\.id) == ["NXR-1040", "NXR-1042"])
    }
}

@MainActor
struct LocalModerationRepositoryTests {
    private func withRepository(
        _ body: (LocalModerationRepository, URL) throws -> Void
    ) throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("NEXUS-LogicTests-\(UUID().uuidString)", isDirectory: true)
        let url = folder.appendingPathComponent("reports.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(LocalModerationRepository(fileURL: url), url)
    }

    @Test func firstLoadSeedsAndWritesAFile() throws {
        try withRepository { repo, url in
            let reports = try repo.loadReports()
            #expect(reports.count == 5)
            #expect(Set(reports.map(\.id)).count == 5)
            #expect(FileManager.default.fileExists(atPath: url.path))
            #expect(try repo.loadReports() == reports)
        }
    }

    @Test func decisionsSurviveANewRepositoryAndViewModel() throws {
        try withRepository { repo, url in
            let model = ModerationViewModel(repository: repo)
            model.loadIfNeeded()
            #expect(model.dismissReport(withID: "NXR-1042", reason: "Evidence assessed in the test fixture"))
            let fresh = ModerationViewModel(repository: LocalModerationRepository(fileURL: url))
            fresh.loadIfNeeded()
            #expect(fresh.report(withID: "NXR-1042")?.status == .dismissed)
            #expect(fresh.pendingCount == 3)
        }
    }

    @Test func emptyArchiveDoesNotReseed() throws {
        try withRepository { repo, _ in
            try repo.saveReports([])
            #expect(try repo.loadReports().isEmpty)
        }
    }

    @Test func corruptFileThrowsWithoutOverwritingIt() throws {
        try withRepository { repo, url in
            _ = try repo.loadReports()
            let invalid = Data("this is not JSON".utf8)
            try invalid.write(to: url)
            #expect(throws: (any Error).self) { try repo.loadReports() }
            #expect(try Data(contentsOf: url) == invalid)
        }
    }

    @Test func unsupportedSchemaIsRejected() throws {
        try withRepository { repo, url in
            _ = try repo.loadReports()
            let unsupported = Data(#"{"schemaVersion":99,"reports":[]}"#.utf8)
            try unsupported.write(to: url)
            #expect(throws: ModerationStorageError.self) { try repo.loadReports() }
            #expect(try Data(contentsOf: url) == unsupported)
        }
    }

    @Test func duplicateIDsCannotOverwriteValidData() throws {
        try withRepository { repo, url in
            let reports = try repo.loadReports()
            let validData = try Data(contentsOf: url)
            #expect(throws: ModerationStorageError.self) {
                try repo.saveReports([reports[0], reports[0]])
            }
            #expect(try Data(contentsOf: url) == validData)
        }
    }

    @Test func dismissedReportRequiresReviewDate() throws {
        try withRepository { repo, _ in
            var reports = try repo.loadReports()
            reports[0].status = .dismissed
            reports[0].reviewedAt = nil
            #expect(throws: ModerationStorageError.self) { try repo.saveReports(reports) }
        }
    }

    @Test func pendingReportCannotHaveReviewDate() throws {
        try withRepository { repo, _ in
            var reports = try repo.loadReports()
            reports[0].reviewedAt = Date()
            #expect(throws: ModerationStorageError.self) { try repo.saveReports(reports) }
        }
    }
}
