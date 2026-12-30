import Foundation

// MARK: - Verification Status

nonisolated enum CoachVerificationStatus: String, Codable, CaseIterable, Identifiable, Sendable {
    case pending
    case approved
    case rejected

    var id: Self { self }

    var title: String {
        switch self {
        case .pending: return "Pending"
        case .approved: return "Approved"
        case .rejected: return "Rejected"
        }
    }
}

// MARK: - Coach Application Model

nonisolated struct CoachApplication: Identifiable, Codable, Equatable, Sendable {
    private(set) var id: String
    let displayName: String
    let username: String
    let game: String
    let rank: String
    let yearsOfExperience: Int
    let biography: String
    let credentials: String
    var hasEvidence: Bool {
        !credentials.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    let submittedAt: Date

    var status: CoachVerificationStatus
    var reviewedAt: Date? = nil
    var reviewNote: String? = nil
    var reviewedBy: String? = nil

    // Only the mislabelled fictional record is eligible. Keep dates, notes
    // and decisions intact. The next normal save persists the corrected key.
    mutating func normalizeSampleReference() {
        if id == "Vortex", displayName == "Vortex", username == "@demo_vortex" {
            id = "NXC-1002"
        }
    }
}

// MARK: - Fictional Sample Applications

nonisolated enum CoachVerificationSampleData {

    static func applications(
        referenceDate: Date = Date()
    ) -> [CoachApplication] {
        [
            CoachApplication(
                id: "NXC-1001",
                displayName: "Phantom",
                username: "@demo_phantom",
                game: "Valorant",
                rank: "Radiant",
                yearsOfExperience: 5,
                biography: "Competitive player specialising in aim training, positioning and team communication.",
                credentials: "Sample tournament history and rank evidence.",
                submittedAt: referenceDate.addingTimeInterval(-3600),
                status: .pending
            ),

            CoachApplication(
                id: "NXC-1002",
                displayName: "Vortex",
                username: "@demo_vortex",
                game: "Overwatch 2",
                rank: "Grandmaster",
                yearsOfExperience: 4,
                biography: "Focuses on team coordination, positioning and competitive improvement.",
                credentials: "Sample competitive profile and coaching experience.",
                submittedAt: referenceDate.addingTimeInterval(-7200),
                status: .pending
            ),

            CoachApplication(
                id: "NXC-1003",
                displayName: "Nova",
                username: "@demo_nova",
                game: "Counter-Strike 2",
                rank: "FACEIT Level 10",
                yearsOfExperience: 6,
                biography: "Helps players improve movement, aim, utility usage and tactical awareness.",
                credentials: "Sample match statistics and tournament achievements.",
                submittedAt: referenceDate.addingTimeInterval(-10800),
                status: .pending
            ),

            CoachApplication(
                id: "NXC-1004",
                displayName: "Shadow",
                username: "@demo_shadow",
                game: "Apex Legends",
                rank: "Master",
                yearsOfExperience: 3,
                biography: "Specialises in squad strategy and ranked progression.",
                credentials: "Sample competitive profile.",
                submittedAt: referenceDate.addingTimeInterval(-86400),
                status: .approved,
                reviewedAt: referenceDate.addingTimeInterval(-43200),
                reviewNote: "Sample application approved."
            )
        ]
    }
}