import Foundation
// Observation belongs to the Apple UI build. Portable logic tests execute the
// same methods without the UI observation macro; they do not verify UI updates.
#if canImport(SwiftUI)
import Observation
#endif

#if canImport(SwiftUI)
@Observable
#endif
@MainActor
final class ModerationViewModel {
    private(set) var reports: [ModerationReport] = []
    private(set) var hasLoaded = false
    private(set) var loadFailed = false
    private(set) var feedbackMessage: String?
    var errorMessage: String?
    var filter: ReportFilter = .pending
    var searchText = ""

    private let repository: any ModerationRepository
    private let now: () -> Date

    init(repository: any ModerationRepository, now: @escaping () -> Date = { Date() }) {
        self.repository = repository
        self.now = now
    }

    var pendingCount: Int { reports.filter { $0.status == .pending }.count }
    var highPriorityCount: Int {
        reports.filter { $0.status == .pending && $0.priority == .high }.count
    }

    var visibleReports: [ModerationReport] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return reports.filter { report in
            let matchesStatus: Bool
            switch filter {
            case .pending: matchesStatus = report.status == .pending
            case .dismissed: matchesStatus = report.status == .dismissed
            case .all: matchesStatus = true
            }
            let matchesSearch = query.isEmpty || [
                report.id, report.reason, report.reportedPlayer, report.kind.title
            ].contains { $0.localizedCaseInsensitiveContains(query) }
            return matchesStatus && matchesSearch
        }.sorted { left, right in
            if left.reportedAt == right.reportedAt { return left.id < right.id }
            return left.reportedAt > right.reportedAt
        }
    }

    func loadIfNeeded() {
        guard !hasLoaded else { return }
        do {
            reports = try repository.loadReports()
            hasLoaded = true
            loadFailed = false
            errorMessage = nil
        } catch {
            loadFailed = true
            errorMessage = "Could not load the local demo reports. \(error.localizedDescription)"
        }
    }

    func report(withID id: String) -> ModerationReport? {
        reports.first { $0.id == id }
    }

    // Called ONLY by the confirmation button. Opening a dialog or cancelling
    // must not call this method. Save first, then update the displayed state.
    @discardableResult
    func dismissReport(withID id: String) -> Bool {
        guard hasLoaded else {
            errorMessage = "Load the reports before reviewing them."
            return false
        }
        guard let index = reports.firstIndex(where: { $0.id == id }) else {
            errorMessage = "The selected report could not be found."
            return false
        }
        guard reports[index].status == .pending else {
            errorMessage = "This report has already been reviewed."
            return false
        }

        var updatedReports = reports
        updatedReports[index].status = .dismissed
        updatedReports[index].reviewedAt = now()
        do {
            try repository.saveReports(updatedReports)
            reports = updatedReports
            errorMessage = nil
            feedbackMessage = "\(id) dismissed. The local demo was saved; no account was penalised."
            return true
        } catch {
            errorMessage = "Could not save the decision. The report is unchanged. \(error.localizedDescription)"
            return false
        }
    }

    // This affects only fictional local demo data, never a live backend.
    @discardableResult
    func resetSampleData() -> Bool {
        let samples = ModerationSampleData.reports(referenceDate: now())
        do {
            try repository.saveReports(samples)
            reports = samples
            hasLoaded = true
            loadFailed = false
            filter = .pending
            searchText = ""
            errorMessage = nil
            feedbackMessage = "Local sample reports restored."
            return true
        } catch {
            errorMessage = "Could not reset the local sample reports. Existing state is unchanged. \(error.localizedDescription)"
            return false
        }
    }
}
