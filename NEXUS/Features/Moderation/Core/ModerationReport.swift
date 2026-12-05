import Foundation

// These value types can be used by both the iOS app and the standalone logic tests.
// Explicit nonisolation keeps Codable independent of Xcode's MainActor default.
nonisolated enum ReportStatus: String, Codable, CaseIterable, Sendable {
    case pending
    case dismissed

    var title: String {
        switch self {
        case .pending: return "Pending"
        case .dismissed: return "Dismissed"
        }
    }
}

nonisolated enum ReportKind: String, Codable, Sendable {
    case clip
    case comment
    case player

    var title: String {
        switch self {
        case .clip: return "Clip"
        case .comment: return "Comment"
        case .player: return "Player"
        }
    }
}

nonisolated enum ReportPriority: String, Codable, Sendable {
    case normal
    case high
}

nonisolated enum ReportFilter: String, CaseIterable, Identifiable, Sendable {
    case pending
    case dismissed
    case all

    var id: Self { self }
    var title: String {
        switch self {
        case .pending: return "Pending"
        case .dismissed: return "Dismissed"
        case .all: return "All"
        }
    }
}

nonisolated struct ModerationReport: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let kind: ReportKind
    let reportedPlayer: String
    let reason: String
    let contentPreview: String
    let reporterNote: String
    let priority: ReportPriority
    let reportedAt: Date
    var status: ReportStatus
    var reviewedAt: Date?
}

// Fictional sample content only. Stable IDs let navigation open the correct record.
nonisolated enum ModerationSampleData {
    static func reports(referenceDate: Date = Date()) -> [ModerationReport] {
        [
            ModerationReport(
                id: "NXR-1042", kind: .comment, reportedPlayer: "@demo_player01",
                reason: "Harassment",
                contentPreview: "A reported comment from a squad discussion.",
                reporterNote: "Repeated personal remarks were reported after the match.",
                priority: .high, reportedAt: referenceDate.addingTimeInterval(-1_800),
                status: .pending
            ),
            ModerationReport(
                id: "NXR-1043", kind: .clip, reportedPlayer: "@demo_player02",
                reason: "Spam",
                contentPreview: "The same promotional clip was posted several times.",
                reporterNote: "Please check whether these uploads are duplicates.",
                priority: .normal, reportedAt: referenceDate.addingTimeInterval(-3_600),
                status: .pending
            ),
            ModerationReport(
                id: "NXR-1044", kind: .player, reportedPlayer: "@demo_player03",
                reason: "Impersonation",
                contentPreview: "A profile claims to represent an existing coach.",
                reporterNote: "The display name resembles another community member.",
                priority: .high, reportedAt: referenceDate.addingTimeInterval(-7_200),
                status: .pending
            ),
            ModerationReport(
                id: "NXR-1045", kind: .comment, reportedPlayer: "@demo_player04",
                reason: "Off-topic content",
                contentPreview: "A comment about a different game in a coaching thread.",
                reporterNote: "The comment may simply have been posted in the wrong place.",
                priority: .normal, reportedAt: referenceDate.addingTimeInterval(-10_800),
                status: .pending
            ),
            ModerationReport(
                id: "NXR-1041", kind: .clip, reportedPlayer: "@demo_player05",
                reason: "Duplicate report",
                contentPreview: "A previously reviewed gameplay highlight.",
                reporterNote: "This sample demonstrates a report that is already dismissed.",
                priority: .normal, reportedAt: referenceDate.addingTimeInterval(-86_400),
                status: .dismissed,
                reviewedAt: referenceDate.addingTimeInterval(-43_200)
            )
        ]
    }
}
