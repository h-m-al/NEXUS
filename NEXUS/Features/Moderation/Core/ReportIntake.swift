import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif

nonisolated enum ReportIntakeError: LocalizedError {
    case missingSession, invalidInput, alreadyPending

    var errorDescription: String? {
        switch self {
        case .missingSession: "Sign in to the Player or Coach demo to submit a report."
        case .invalidInput: "Choose a reason and include a valid item to review."
        case .alreadyPending: "Your report for this item is already in the review queue."
        }
    }
}

@MainActor
struct LocalReportIntake {
    let repository: any ModerationRepository
    let currentPersona: () -> String?
    let now: () -> Date

    init(repository: any ModerationRepository, currentPersona: @escaping () -> String?, now: @escaping () -> Date = { Date() }) {
        self.repository = repository
        self.currentPersona = currentPersona
        self.now = now
    }

    @discardableResult
    func submit(_ request: NexusReportRequest) throws -> String {
        guard let sender = currentPersona(), ["player", "coach"].contains(sender) else { throw ReportIntakeError.missingSession }
        let subject = request.subjectID.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = request.reportedUser.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = request.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let evidence = request.evidence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...180).contains(subject.count), (1...100).contains(name.count),
              (1...300).contains(reason.count), (1...4096).contains(evidence.count),
              let kind = ReportKind(rawValue: request.kind.rawValue) else { throw ReportIntakeError.invalidInput }
        var records = try repository.loadReports()
        guard !records.contains(where: {
            $0.status == .pending && $0.evidenceKind == kind && $0.subjectID == subject && $0.submittedBy == sender
        }) else { throw ReportIntakeError.alreadyPending }
        let id = "NXR-" + UUID().uuidString
        records.append(ModerationReport(id: id, kind: kind, reportedPlayer: name, reason: reason,
            contentPreview: evidence, reporterNote: "Submitted from the " + sender + " demo.", priority: .normal,
            reportedAt: now(), status: .pending, reviewedAt: nil, submittedBy: sender, subjectID: subject))
        try repository.saveReports(records)
        return id
    }
}

@MainActor
struct ApprovedCoachDirectory {
    let repository: any CoachVerificationRepository

    func listings() throws -> [String: String] {
        var result: [String: String] = [:]
        for application in try repository.loadApplications() where application.status == .approved {
            result[application.displayName.lowercased()] = application.game
        }
        return result
    }
}
