import Foundation
import Testing
@testable import NEXUSModerationCore

@Suite @MainActor
struct IndependentAuditModeration {
    private func tempFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NEXUS-Audit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func repositoryRejectsReviewBeforeReportOnSaveAndLoad() throws {
        let directory = try tempFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("reports.json")
        let repo = LocalModerationRepository(fileURL: url)
        var records = ModerationSampleData.reports(referenceDate: Date(timeIntervalSince1970: 100_000))
        records[0].status = .warned
        records[0].reviewedAt = records[0].reportedAt.addingTimeInterval(-1)
        #expect(throws: ModerationStorageError.self) { try repo.saveReports(records) }
        struct Archive: Codable { let schemaVersion: Int; let reports: [ModerationReport] }
        try JSONEncoder().encode(Archive(schemaVersion: 1, reports: records)).write(to: url)
        #expect(throws: ModerationStorageError.self) { _ = try repo.loadReports() }
    }

    @Test func fourReportOutcomesSurviveFreshDiskRepository() throws {
        let directory = try tempFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("reports.json")
        let now = Date(timeIntervalSince1970: 100_000)
        let repo = LocalModerationRepository(fileURL: url)
        let records = ModerationSampleData.reports(referenceDate: now)
        try repo.saveReports(records)
        let vm = ModerationViewModel(repository: repo, now: { now })
        vm.loadIfNeeded()
        let actions: [ReportStatus] = [.warned, .suspended, .banned, .dismissed]
        for (record, action) in zip(records.prefix(4), actions) {
            #expect(vm.reviewReport(withID: record.id, decision: action, reason: "Evidence assessed in the test fixture"))
        }
        let reopened = try LocalModerationRepository(fileURL: url).loadReports()
        #expect(Array(reopened.prefix(4).map(\.status)) == actions)
        #expect(reopened.prefix(4).allSatisfy { $0.reviewedAt == now })
    }

    @Test func invalidCoachChronologyPreservesGoodFile() throws {
        let directory = try tempFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("coaches.json")
        let repo = LocalCoachVerificationRepository(fileURL: url)
        var applications = CoachVerificationSampleData.applications(referenceDate: Date(timeIntervalSince1970: 100_000))
        try repo.saveApplications(applications)
        let before = try Data(contentsOf: url)
        applications[0].status = .approved
        applications[0].reviewedAt = applications[0].submittedAt.addingTimeInterval(-1)
        #expect(throws: CoachVerificationStorageError.self) { try repo.saveApplications(applications) }
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func whitespaceOnlyCoachRejectionPreservesGoodFile() throws {
        let directory = try tempFolder()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("coaches.json")
        let now = Date(timeIntervalSince1970: 100_000)
        let repo = LocalCoachVerificationRepository(fileURL: url)
        var applications = CoachVerificationSampleData.applications(referenceDate: now)
        try repo.saveApplications(applications)
        let before = try Data(contentsOf: url)
        applications[0].status = .rejected
        applications[0].reviewedAt = now
        applications[0].reviewNote = " \n\t "
        #expect(throws: CoachVerificationStorageError.self) { try repo.saveApplications(applications) }
        #expect(try Data(contentsOf: url) == before)
    }
}
