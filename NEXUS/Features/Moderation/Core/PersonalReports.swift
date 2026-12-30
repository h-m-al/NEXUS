import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif

/// Only these reviewed phrases can cross the boundary from Admin to a reporter.
/// Neither the action against an account nor the moderator's free text is public.
nonisolated enum ReporterExplanation: String, CaseIterable, Codable, Sendable {
    case noBreach, insufficientContext, duplicate, conduct, safety, spam

    var title: String {
        switch self {
        case .noBreach: "No rule violation"
        case .insufficientContext: "Insufficient context"
        case .duplicate: "Duplicate report"
        case .conduct: "Conduct guidelines"
        case .safety: "Safety or privacy"
        case .spam: "Spam or repeated content"
        }
    }

    var message: String {
        switch self {
        case .noBreach: "The moderator found no rule violation in the content you reported."
        case .insufficientContext: "There wasn’t enough context to confirm a violation. No action was taken."
        case .duplicate: "This report duplicates an earlier report about the same issue."
        case .conduct: "The moderator found a breach of the community’s conduct guidelines and recorded a response."
        case .safety: "The moderator recorded a response to a safety or privacy concern."
        case .spam: "The moderator identified spam or repeated content and recorded a response."
        }
    }

    static func choices(for decision: ReportStatus) -> [Self] {
        switch decision {
        case .pending: []
        case .dismissed: [.noBreach, .insufficientContext, .duplicate]
        case .warned, .suspended, .banned: [.conduct, .safety, .spam]
        }
    }
}

/// A receipt is a deliberately small projection. It cannot carry the other
/// account, private messages, staff notes, the reviewer or the sanction.
nonisolated struct PersonalReportReceipt: Identifiable, Equatable, Sendable {
    enum Status: String, Sendable {
        case pending = "Pending", reviewed = "Reviewed", dismissed = "Dismissed"
    }

    let id: String
    let category: ReportKind
    let reason: String
    let content: String
    let catalogID: String?
    let submittedAt: Date
    let status: Status
    let reviewedAt: Date?
    let explanation: String?

    var displayExplanation: String {
        if let explanation { return explanation }
        switch status {
        case .pending: return "Waiting for the Admin demo to review this report on this device."
        case .dismissed: return "The moderator closed this report without action. No separate explanation was shared."
        case .reviewed: return "The moderator recorded a decision. No separate explanation was shared."
        }
    }

    fileprivate init(_ report: ModerationReport) {
        id = report.id
        category = report.evidenceKind
        reason = report.reason
        catalogID = report.catalogSubject
        switch report.evidenceKind {
        case .clip, .comment: content = report.contentPreview
        case .message: content = "You reported a private message. Message text stays out of your receipt."
        case .player: content = "You reported a player. Account details stay private."
        }
        submittedAt = report.reportedAt
        reviewedAt = report.reviewedAt
        switch report.status {
        case .pending: status = .pending
        case .dismissed: status = .dismissed
        case .warned, .suspended, .banned: status = .reviewed
        }
        if let note = report.reporterExplanation, ReporterExplanation.choices(for: report.status).contains(note) {
            explanation = note.message
        } else {
            explanation = nil
        }
    }
}

@MainActor
struct SubmittedReport {
    let id: String
    let history: PersonalReports
}

typealias LocalReportAction = @MainActor (NexusReportRequest) throws -> SubmittedReport

/// Bind to the presenting persona and recheck the live role on every operation,
/// including links retained across a role change or sign-out.
@MainActor
struct PersonalReports {
    private let intake: LocalReportIntake
    private let owner: String

    init(intake: LocalReportIntake, owner: String) {
        self.intake = intake
        self.owner = owner
    }

    var isActive: Bool {
        (owner == "player" || owner == "coach") && intake.currentPersona() == owner
    }

    func submit(_ request: NexusReportRequest) throws -> SubmittedReport {
        guard isActive else { throw ReportIntakeError.missingSession }
        let id = try intake.submit(request)
        return SubmittedReport(id: id, history: self)
    }

    func receipts() throws -> [PersonalReportReceipt] {
        try owned().map(PersonalReportReceipt.init).sorted {
            $0.submittedAt == $1.submittedAt ? $0.id < $1.id : $0.submittedAt > $1.submittedAt
        }
    }

    func receipt(id: String) throws -> PersonalReportReceipt? {
        try owned().first { $0.id == id }.map(PersonalReportReceipt.init)
    }

    private func owned() throws -> [ModerationReport] {
        guard isActive else { throw ReportIntakeError.missingSession }
        return try intake.repository.loadReports().filter { $0.submittedBy == owner }
    }
}

nonisolated struct PersonalDecisionRequest: Identifiable {
    let id = UUID()
    let reportID: String
    let decision: ReportStatus
    let title: String
    let effect: String
    let reason: String
    var message: ReporterExplanation?
    var banPhrase = ""

    var canConfirm: Bool {
        guard let message, ReporterExplanation.choices(for: decision).contains(message),
              ReviewQuery.reason(reason) != nil else { return false }
        return decision != .banned || banPhrase == "BAN"
    }
}
