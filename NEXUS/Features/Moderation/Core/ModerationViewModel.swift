import Foundation

#if canImport(SwiftUI)
import Observation
#endif

#if canImport(SwiftUI)
@Observable
#endif
@MainActor
final class ModerationViewModel {

    // MARK: - State

    private(set) var reports: [ModerationReport] = []
    private(set) var hasLoaded = false
    private(set) var loadFailed = false
    private(set) var feedbackMessage: String?

    var errorMessage: String?
    var category: ModerationCategory = .all
    var filter: ReportFilter = .pending
    var searchText = ""

    // MARK: - Dependencies

    private let repository: any ModerationRepository
    private let now: () -> Date
    private let allowsReview: () -> Bool

    init(
        repository: any ModerationRepository,
        allowsReview: @escaping () -> Bool,
        now: @escaping () -> Date = { Date() }
    ) {
        self.repository = repository
        self.now = now
        self.allowsReview = allowsReview
    }

    // Portable fixtures can construct an isolated reviewer without an app session.
    #if SWIFT_PACKAGE
    convenience init(repository: any ModerationRepository, now: @escaping () -> Date = { Date() }) {
        self.init(repository: repository, allowsReview: { true }, now: now)
    }
    #endif

    func endReviewSession() {
        reports = []
        hasLoaded = false
        loadFailed = false
        feedbackMessage = nil
        errorMessage = nil
        searchText = ""
        filter = .pending
        category = .all
    }

    private func checkAccess() -> Bool {
        guard allowsReview() else {
            endReviewSession()
            errorMessage = "Open the Admin demo to review local records."
            return false
        }
        return true
    }

    // MARK: - Statistics

    var pendingCount: Int {
        reports.filter { $0.status == .pending }.count
    }

    var highPriorityCount: Int {
        reports.filter {
            $0.status == .pending && $0.priority == .high
        }.count
    }

    var reviewedCount: Int {
        reports.filter { $0.status != .pending }.count
    }

    var totalCount: Int {
        reports.count
    }

    // MARK: - Search and Filtering

    var visibleReports: [ModerationReport] {

        let query = searchText.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        return reports.filter { report in

            let matchesStatus: Bool

            switch filter {
            case .pending:
                matchesStatus = report.status == .pending

            case .reviewed:
                matchesStatus = report.status != .pending

            case .dismissed:
                matchesStatus = report.status == .dismissed

            case .all:
                matchesStatus = true
            }

            let matchesSearch = query.isEmpty || [
                report.id,
                report.reason,
                report.reportedPlayer,
                report.evidenceKind.title,
                report.status.title
            ].contains {
                $0.localizedCaseInsensitiveContains(query)
            }

            return matchesStatus && matchesSearch && category.includes(report)

        }.sorted { left, right in

            if left.reportedAt == right.reportedAt {
                return left.id < right.id
            }

            return left.reportedAt > right.reportedAt
        }
    }

    // MARK: - Load Reports

    func loadIfNeeded() {

        guard checkAccess(), !hasLoaded else { return }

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

    // MARK: - Find Report

    func report(withID id: String) -> ModerationReport? {
        reports.first { $0.id == id }
    }

    // MARK: - Moderation Actions

    @discardableResult
    func dismissReport(withID id: String) -> Bool {
        reviewReport(withID: id, decision: .dismissed)
    }

    @discardableResult
    func warnPlayer(withID id: String) -> Bool {
        reviewReport(withID: id, decision: .warned)
    }

    @discardableResult
    func suspendPlayer(withID id: String) -> Bool {
        reviewReport(withID: id, decision: .suspended)
    }

    @discardableResult
    func banPlayer(withID id: String) -> Bool {
        reviewReport(withID: id, decision: .banned)
    }

    // MARK: - Process Moderation Decision

    @discardableResult
    func reviewReport(
        withID id: String,
        decision: ReportStatus
    ) -> Bool {

        feedbackMessage = nil
        errorMessage = nil

        guard checkAccess() else { return false }
        guard hasLoaded else {
            errorMessage = "Load the reports before reviewing them."
            return false
        }

        guard decision != .pending else {
            errorMessage = "Choose a valid moderation decision."
            return false
        }

        do { reports = try repository.reportsForReview(cached: reports) }
        catch {
            errorMessage = "The latest records could not be read. Try again before making a decision."
            return false
        }

        guard let index = reports.firstIndex(
            where: { $0.id == id }
        ) else {
            errorMessage = "The selected report could not be found."
            return false
        }

        guard reports[index].status == .pending else {
            errorMessage = "This report has already been reviewed."
            return false
        }

        let reviewDate = now()
        guard reviewDate >= reports[index].reportedAt else {
            errorMessage = "A decision must be dated on or after the report."
            return false
        }

        var updatedReports = reports

        updatedReports[index].status = decision
        updatedReports[index].reviewedAt = reviewDate
        updatedReports[index].reviewedBy = "admin"

        // Save before updating the displayed state.

        do {
            try repository.saveReports(updatedReports)

            reports = updatedReports
            errorMessage = nil

            switch decision {
            case .warned:
                feedbackMessage = "\(id): Warning recorded locally."

            case .suspended:
                feedbackMessage = "\(id): Suspension recorded locally."

            case .banned:
                feedbackMessage = "\(id): Ban recorded locally."

            case .dismissed:
                feedbackMessage = "\(id) dismissed. The local demo was saved; no account was penalised."

            case .pending:
                break
            }

            return true

        } catch {
            errorMessage = "Could not save the decision. The report is unchanged. \(error.localizedDescription)"

            return false
        }
    }

    // MARK: - Reset Sample Data

    @discardableResult
    func resetSampleData() -> Bool {
        guard checkAccess() else { return false }

        let samples = ModerationSampleData.reports(
            referenceDate: now()
        )

        do {
            let submitted: [ModerationReport]
            do { submitted = try repository.loadReports().filter { $0.submittedBy != nil } }
            catch is DecodingError where loadFailed { submitted = [] }
            catch ModerationStorageError.invalidRecords where loadFailed { submitted = [] }
            let restored = samples + submitted
            try repository.saveReports(restored)

            reports = restored
            hasLoaded = true
            loadFailed = false
            category = .all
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