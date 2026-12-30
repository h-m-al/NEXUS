import Foundation
import Testing
@testable import NEXUSModerationCore

@MainActor
struct ReviewIntegrityTests {
    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("NEXUS-review-" + UUID().uuidString)
            .appendingPathComponent("records.json")
    }

    @Test func categorySearchAndStatusIntersectAndResetTogether() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let model = ModerationViewModel(repository: LocalModerationRepository(fileURL: url))
        model.loadIfNeeded()
        model.category = .clips
        model.filter = .all
        #expect(Set(model.visibleReports.map(\.id)) == ["NXR-1043", "NXR-1041"])
        model.searchText = "  DUPLICATE  "
        #expect(model.visibleReports.map(\.id) == ["NXR-1041"])
        model.filter = .pending
        #expect(model.visibleReports.isEmpty)
        #expect(model.resetSampleData())
        #expect(model.category == .all)
        #expect(model.filter == .all && model.visibleReports.count == 5)
        model.filter = .pending
        #expect(model.visibleReports.count == 4)
        model.category = .users
        #expect(model.visibleReports.map(\.id) == ["NXR-1044"])
        model.category = .comments
        #expect(model.visibleReports.count == 2)
    }

    @Test func backwardsClockCannotRecordAnEarlierDecision() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let repo = LocalModerationRepository(fileURL: url)
        let model = ModerationViewModel(repository: repo, now: { Date(timeIntervalSince1970: 1) })
        model.loadIfNeeded()
        let before = try Data(contentsOf: url)
        #expect(!model.warnPlayer(withID: "NXR-1042", reason: "Evidence assessed in the test fixture"))
        #expect(model.report(withID: "NXR-1042")?.status == .pending)
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func rejectedApplicationRequiresAReasonInStorage() throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let repo = LocalCoachVerificationRepository(fileURL: url)
        var records = try repo.loadApplications()
        let before = try Data(contentsOf: url)
        records[0].status = .rejected
        records[0].reviewedAt = records[0].submittedAt
        records[0].reviewNote = "   "
        #expect(throws: CoachVerificationStorageError.self) { try repo.saveApplications(records) }
        #expect(try Data(contentsOf: url) == before)
    }
}
