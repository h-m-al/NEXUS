import Foundation

// MARK: - Report Status

nonisolated enum ReportStatus: String, Codable, CaseIterable, Sendable {
    case pending
    case dismissed
    case warned
    case suspended
    case banned

    var title: String {
        switch self {
        case .pending: return "Pending"
        case .dismissed: return "Dismissed"
        case .warned: return "Warning recorded"
        case .suspended: return "Suspension recorded"
        case .banned: return "Ban recorded"
        }
    }
}

// MARK: - Report Kind

nonisolated enum ReportKind: String, Codable, Sendable {
    case clip
    case comment
    case message
    case player

    var title: String {
        switch self {
        case .clip: return "Clip"
        case .comment: return "Comment"
        case .message: return "Direct message"
        case .player: return "Player"
        }
    }
}

// MARK: - Report Priority

nonisolated enum ReportPriority: String, Codable, Sendable {
    case normal
    case high
}

// MARK: - Report Filter

nonisolated enum ReportFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case pending
    case reviewed
    case dismissed

    var id: Self { self }

    var title: String {
        switch self {
        case .pending: return "Pending"
        case .reviewed: return "Reviewed"
        case .dismissed: return "Dismissed"
        case .all: return "All"
        }
    }
}

// MARK: - Moderation Report Model

nonisolated struct ModerationReport: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let kind: ReportKind
    var evidenceKind: ReportKind {
        // Early Future archives used a comment with a DM-prefixed subject for submitted messages.
        if kind == .comment, submittedBy != nil, subjectID?.hasPrefix("dm-") == true { return .message }
        return kind
    }
    /// Text-only fixtures and unrelated reports must never borrow another clip.
    var catalogSubject: String? {
        guard evidenceKind == .clip, submittedBy != nil else { return nil }
        return subjectID
    }
    let reportedPlayer: String
    let reason: String
    let contentPreview: String
    let reporterNote: String
    let priority: ReportPriority
    let reportedAt: Date

    var status: ReportStatus
    var reviewedAt: Date?
    var submittedBy: String? = nil
    var subjectID: String? = nil
    var reviewedBy: String? = nil
    // Optional in version 1 so earlier local decisions remain readable.
    var decisionReason: String? = nil
    // Optional on older archives. Never fall back to the private decision reason.
    var reporterExplanation: ReporterExplanation? = nil
}

// MARK: - Fictional Sample Data

nonisolated enum ModerationSampleData {

    static func reports(referenceDate: Date = Date()) -> [ModerationReport] {
        [
            ModerationReport(
                id: "NXR-1042",
                kind: .comment,
                reportedPlayer: "@demo_player01",
                reason: "Harassment",
                contentPreview: "A reported comment from a squad discussion.",
                reporterNote: "Repeated personal remarks were reported after the match.",
                priority: .high,
                reportedAt: referenceDate.addingTimeInterval(-1_800),
                status: .pending
            ),

            ModerationReport(
                id: "NXR-1043",
                kind: .clip,
                reportedPlayer: "@demo_player02",
                reason: "Spam",
                contentPreview: "The same promotional clip was posted several times.",
                reporterNote: "Please check whether these uploads are duplicates.",
                priority: .normal,
                reportedAt: referenceDate.addingTimeInterval(-3_600),
                status: .pending
            ),

            ModerationReport(
                id: "NXR-1044",
                kind: .player,
                reportedPlayer: "@demo_player03",
                reason: "Impersonation",
                contentPreview: "A profile claims to represent an existing coach.",
                reporterNote: "The display name resembles another community member.",
                priority: .high,
                reportedAt: referenceDate.addingTimeInterval(-7_200),
                status: .pending
            ),

            ModerationReport(
                id: "NXR-1045",
                kind: .comment,
                reportedPlayer: "@demo_player04",
                reason: "Off-topic content",
                contentPreview: "A comment about a different game in a coaching thread.",
                reporterNote: "The comment may simply have been posted in the wrong place.",
                priority: .normal,
                reportedAt: referenceDate.addingTimeInterval(-10_800),
                status: .pending
            ),

            ModerationReport(
                id: "NXR-1041",
                kind: .clip,
                reportedPlayer: "@demo_player05",
                reason: "Duplicate report",
                contentPreview: "A previously reviewed gameplay highlight.",
                reporterNote: "This sample demonstrates a report that is already dismissed.",
                priority: .normal,
                reportedAt: referenceDate.addingTimeInterval(-86_400),
                status: .dismissed,
                reviewedAt: referenceDate.addingTimeInterval(-43_200)
            )
        ]
    }
}

// MARK: - Report category

nonisolated enum ModerationCategory: String, CaseIterable, Identifiable {
    case all = "All"
    case clips = "Clips"
    case comments = "Comments"
    case messages = "Messages"
    case users = "Users"

    var id: Self { self }

    func includes(_ report: ModerationReport) -> Bool {
        switch self {
        case .all:
            return true

        case .clips:
            return report.kind == .clip

        case .comments:
            return report.evidenceKind == .comment

        case .messages:
            return report.evidenceKind == .message

        case .users:
            return report.kind == .player
        }
    }
}
