import Foundation

#if canImport(SwiftUI)
import Observation
#endif

// MARK: - Application Filter

nonisolated enum CoachVerificationFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case pending = "Pending"
    case approved = "Approved"
    case rejected = "Rejected"

    var id: Self { self }

    var title: String { rawValue }
}

// MARK: - ViewModel

#if canImport(SwiftUI)
@Observable
#endif
@MainActor
final class CoachVerificationViewModel {

    // MARK: - State

    private(set) var applications: [CoachApplication] = []
    private(set) var hasLoaded = false
    private(set) var loadFailed = false
    private(set) var feedbackMessage: String?

    var errorMessage: String?
    var searchText = ""
    var oldestFirst = false
    var filter: CoachVerificationFilter = .all

    // MARK: - Dependencies

    private let repository: any CoachVerificationRepository
    private let now: () -> Date
    private let allowsReview: () -> Bool

    init(
        repository: any CoachVerificationRepository,
        allowsReview: @escaping () -> Bool,
        now: @escaping () -> Date = { Date() }
    ) {
        self.repository = repository
        self.now = now
        self.allowsReview = allowsReview
    }

    // Portable fixtures can construct an isolated reviewer without an app session.
    #if SWIFT_PACKAGE
    convenience init(repository: any CoachVerificationRepository, now: @escaping () -> Date = { Date() }) {
        self.init(repository: repository, allowsReview: { true }, now: now)
    }
    #endif

    func endReviewSession() {
        applications = []
        hasLoaded = false
        loadFailed = false
        feedbackMessage = nil
        errorMessage = nil
        clearFilters()
    }

    var hasFilters: Bool {
        filter != .all || !searchText.isEmpty
    }

    func clearFilters() {
        searchText = ""
        oldestFirst = false
        filter = .all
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

    var totalCount: Int {
        applications.count
    }

    var pendingCount: Int {
        applications.filter {
            $0.status == .pending
        }.count
    }

    var approvedCount: Int {
        applications.filter {
            $0.status == .approved
        }.count
    }

    var rejectedCount: Int {
        applications.filter {
            $0.status == .rejected
        }.count
    }

    // MARK: - Search and Filtering

    var visibleApplications: [CoachApplication] {

        let query = ReviewQuery(searchText)

        return applications.filter { application in

            let matchesStatus: Bool

            switch filter {
            case .all:
                matchesStatus = true

            case .pending:
                matchesStatus = application.status == .pending

            case .approved:
                matchesStatus = application.status == .approved

            case .rejected:
                matchesStatus = application.status == .rejected
            }

            guard matchesStatus else { return false }
            return query.includes([
                application.id,
                application.displayName,
                application.username,
                application.game,
                application.rank,
                application.status.title
            ])

        }.sorted { left, right in

            if left.submittedAt == right.submittedAt {
                return left.id < right.id
            }

            return oldestFirst ? left.submittedAt < right.submittedAt : left.submittedAt > right.submittedAt
        }
    }

    // MARK: - Load Applications

    func loadIfNeeded() {

        guard checkAccess(), !hasLoaded else { return }

        do {
            applications = try repository.loadApplications()

            hasLoaded = true
            loadFailed = false
            errorMessage = nil

        } catch {
            loadFailed = true
            errorMessage = "Could not load coach applications. \(error.localizedDescription)"
        }
    }

    // MARK: - Find Application

    func application(withID id: String) -> CoachApplication? {
        applications.first { $0.id == id }
    }

    // MARK: - Approve Coach

    @discardableResult
    func approveApplication(
        withID id: String,
        note: String
    ) -> Bool {

        reviewApplication(
            withID: id,
            decision: .approved,
            note: note
        )
    }

    // MARK: - Reject Coach

    @discardableResult
    func rejectApplication(
        withID id: String,
        reason: String
    ) -> Bool {

        reviewApplication(
            withID: id,
            decision: .rejected,
            note: reason
        )
    }

    // MARK: - Process Verification Decision

    @discardableResult
    func reviewApplication(
        withID id: String,
        decision: CoachVerificationStatus,
        note: String
    ) -> Bool {

        feedbackMessage = nil
        errorMessage = nil

        guard checkAccess() else { return false }
        guard hasLoaded else {
            errorMessage = "Load the coach applications first."
            return false
        }

        guard decision != .pending else {
            errorMessage = "Choose a valid verification decision."
            return false
        }

        let inspected = application(withID: id)
        do { applications = try repository.loadApplications() }
        catch {
            errorMessage = "The latest records could not be read. Try again before making a decision."
            return false
        }

        guard let index = applications.firstIndex(
            where: { $0.id == id }
        ) else {
            errorMessage = "The selected application could not be found."
            return false
        }

        guard applications[index].status == .pending else {
            errorMessage = "This application has already been reviewed."
            return false
        }

        guard inspected == applications[index] else {
            errorMessage = "The application changed. Check the new evidence before deciding."
            return false
        }
        guard decision != .approved || applications[index].hasEvidence else {
            errorMessage = "Written experience is missing. Approval requires a statement."
            return false
        }
        guard let cleanNote = ReviewQuery.reason(note) else {
            errorMessage = "Please provide a reason for your decision in 8–500 characters."
            return false
        }

        let reviewDate = now()

        guard reviewDate >= applications[index].submittedAt else {
            errorMessage = "The review date is invalid."
            return false
        }

        var updatedApplications = applications

        updatedApplications[index].status = decision
        updatedApplications[index].reviewedAt = reviewDate
        updatedApplications[index].reviewedBy = "admin"
        updatedApplications[index].reviewNote = cleanNote

        do {
            try repository.saveApplications(updatedApplications)

            applications = updatedApplications
            errorMessage = nil

            let name = updatedApplications[index].displayName

            switch decision {
            case .approved:
                feedbackMessage = "\(name)'s approval was recorded locally."

            case .rejected:
                feedbackMessage = "\(name)'s rejection was recorded locally."

            case .pending:
                break
            }

            return true

        } catch {
            errorMessage = "Could not save the verification decision. The application is unchanged. \(error.localizedDescription)"
            return false
        }
    }

    // MARK: - Reset Sample Applications

    @discardableResult
    func resetSampleData() -> Bool {
        guard checkAccess() else { return false }

        let samples = CoachVerificationSampleData.applications(
            referenceDate: now()
        )

        do {
            let sampleIDs = Set(samples.map(\.id))
            let otherApplications: [CoachApplication]
            do { otherApplications = try repository.loadApplications().filter { !sampleIDs.contains($0.id) } }
            catch is DecodingError where loadFailed { otherApplications = [] }
            catch CoachVerificationStorageError.invalidRecords where loadFailed { otherApplications = [] }
            let restored = samples + otherApplications
            try repository.saveApplications(restored)

            applications = restored
            hasLoaded = true
            loadFailed = false

            clearFilters()
            errorMessage = nil
            feedbackMessage = "Local sample applications restored."

            return true

        } catch {
            errorMessage = "Could not reset the sample applications. \(error.localizedDescription)"
            return false
        }
    }
}