import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif

nonisolated struct CoachingListing: Identifiable, Equatable {
    let id: String
    let name: String
    let game: String
    let language: String?
    let rank: String?
    let style: String?
    let specialty: String
    let experience: String
    let hourlyFils: Int?
    let sampleRating: String?
    let automaticConfirmation: Bool
    let reviewedApplication: Bool

    static let studioID = "orbit-coach"
    static let fixtures = [
        Self(id: studioID, name: "Coach Faisal", game: "VALORANT", language: "Arabic", rank: "Platinum", style: "Competitive",
             specialty: "Positioning and retakes", experience: "Four seasons leading coordinated teams. Bring one round where your timing broke down.",
             hourlyFils: 8_000, sampleRating: "4.9 · 30 sample reviews", automaticConfirmation: false, reviewedApplication: false),
        Self(id: "pearl-boost", name: "PearlBoost", game: "Rocket League", language: "English", rank: "Gold", style: "Competitive",
             specialty: "Rotations under pressure", experience: "Three years reviewing doubles and 3v3 replays, one defensive decision at a time.",
             hourlyFils: 6_000, sampleRating: "4.8 · 19 sample reviews", automaticConfirmation: true, reviewedApplication: false),
        Self(id: "ridge-runner", name: "RidgeRunner", game: "Apex Legends", language: "French", rank: "Bronze", style: "Casual",
             specialty: "Safer drops and rotations", experience: "Two seasons coaching new squads on ring timing and safer routes.",
             hourlyFils: 7_500, sampleRating: "4.7 · 14 sample reviews", automaticConfirmation: true, reviewedApplication: false)
    ]

    static func directory(approvedCoaches: [String: String]) -> [Self] {
        fixtures + approvedCoaches.sorted { $0.key < $1.key }.map { name, game in
            Self(id: "reviewed/" + name, name: name.capitalized, game: game, language: nil, rank: nil, style: nil,
                 specialty: "Locally approved coach", experience: "This listing follows an approved application in the Admin demo. Availability and coaching rates have yet to be published.",
                 hourlyFils: nil, sampleRating: nil, automaticConfirmation: false, reviewedApplication: true)
        }
    }

    func quote(minutes: Int) -> Int? {
        guard let hourlyFils, (0...1_000_000_000).contains(hourlyFils), CoachingBooking.durations.contains(minutes) else { return nil }
        return hourlyFils * minutes / 60
    }

    static func amount(_ fils: Int) -> String {
        let fraction = String(fils % 1000)
        return "BD \(fils / 1000)." + String(repeating: "0", count: 3 - fraction.count) + fraction
    }
}

nonisolated enum StudioAgenda {
    static func title(requests: Int, ready: Int, waiting: Int, scheduled: Bool) -> String {
        if requests > 0 && ready > 0 { return "\(requests + ready) items need attention" }
        if requests > 0 { return requests == 1 ? "1 request to review" : "\(requests) requests to review" }
        if ready > 0 { return ready == 1 ? "1 session to complete" : "\(ready) sessions to complete" }
        if waiting > 0 { return "Waiting for player replies" }
        return scheduled ? "Session scheduled" : "You’re up to date"
    }
}

nonisolated struct CoachingSlot: Identifiable, Codable, Equatable {
    let id: String
    let coachID: String
    let start: Date
    let end: Date
    var withdrawn = false
}

nonisolated enum CoachingStatus: String, Codable {
    case requested = "Requested"
    case confirmed = "Confirmed"
    case completed = "Completed"
    case cancelled = "Cancelled"
    case declined = "Declined"
    case expired = "Expired request"
}

nonisolated struct CoachingProposal: Codable, Equatable {
    let slotID: String
    let start: Date
    let minutes: Int
    let reason: String
    var end: Date { start.addingTimeInterval(Double(minutes) * 60) }
    static func valid(_ reason: String) -> Bool {
        SharingSafety.decisionReason(reason, limit: 300) == reason
    }
    // Read old private archives under the format they were saved with.
    static func readable(_ reason: String) -> Bool {
        let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        return text == reason && (8...300).contains(text.unicodeScalars.count)
    }
}

nonisolated struct CoachingBooking: Identifiable, Codable, Equatable {
    static let durations = [30, 45, 60]
    let id: String
    let coachID: String
    let playerID: String
    var slotID: String
    var start: Date
    var minutes: Int
    var priceFils: Int
    let focus: String
    let created: Date
    var updated: Date
    var status: CoachingStatus
    var practicePlan: PracticePlan?
    var proposal: CoachingProposal?
    var declineReason: String?
    var end: Date { start.addingTimeInterval(Double(minutes) * 60) }
    func statusText(at date: Date) -> String {
        status == .requested && date >= start ? "Expired request" : status.rawValue
    }
    var occupiesTime: Bool { status != .cancelled && status != .declined && status != .expired }
    func occupiesTime(at instant: Date) -> Bool {
        occupiesTime && !(status == .requested && start <= instant)
    }
    var playerName: String { playerID == "practice-player" ? "Practice partner" : "Player demo" }
}

nonisolated enum CoachingIssue: LocalizedError, Equatable {
    case permission, invalidTime, slotConflict, bookingConflict, unavailable, staleRequest, invalidFocus, invalidState, invalidReason, invalidArchive

    var errorDescription: String? {
        switch self {
        case .permission: return "This demo role cannot perform that action."
        case .invalidTime: return "Choose a future time on a 15-minute boundary and a supported duration."
        case .slotConflict: return "These coaching hours overlap another published window."
        case .bookingConflict: return "You or the coach already have a session at this time. Choose another start."
        case .staleRequest: return "This session changed in another window. Review its latest details before trying again."
        case .unavailable: return "That opening has changed. Review the latest availability."
        case .invalidFocus: return "Describe your training goal in 1–160 characters."
        case .invalidState: return "This session has changed or is outside the time for that action."
        case .invalidReason: return "Give your player a reason in 8–300 characters."
        case .invalidArchive: return "The local coaching schedule could not be validated. Its saved data has been preserved."
        }
    }
}

nonisolated struct CoachingMilestone: Identifiable {
    let id: String
    let title: String
    let category: String
    let detail: String
    let symbol: String
    let current: Int
    let goal: Int
    var earned: Bool { current >= goal }

    static func unlocked(completing id: String, bookings: [CoachingBooking]) -> [Self] {
        guard bookings.contains(where: { $0.id == id && $0.status == .completed }) else { return [] }
        let alreadyEarned = Set(progress(bookings: bookings.filter { $0.id != id }).filter(\.earned).map(\.id))
        return progress(bookings: bookings).filter { $0.earned && !alreadyEarned.contains($0.id) }
    }

    static func progress(bookings: [CoachingBooking]) -> [Self] {
        progress(completedMinutes: bookings.filter { $0.status == .completed }.map(\.minutes))
    }

    static func progress(completedMinutes: [Int]) -> [Self] {
        progress(count: completedMinutes.count, minutes: completedMinutes.reduce(0, +))
    }

    static func recommendation(positiveReviews: Int) -> Self {
        Self(id: "recommended", title: "Player recommended", category: "Player feedback",
             detail: "Receive four or five stars from three completed coaching sessions.", symbol: "star.circle",
             current: positiveReviews, goal: 3)
    }

    static func progress(count: Int, minutes: Int) -> [Self] {
        return [
            Self(id: "first", title: "First whistle", category: "Practice", detail: "Complete your first coaching session.", symbol: "whistle",
                 current: count, goal: 1),
            Self(id: "lessons", title: "Repeatable results", category: "Consistency", detail: "Complete five sessions.", symbol: "repeat",
                 current: count, goal: 5),
            Self(id: "hours", title: "Time on task", category: "Experience", detail: "Coach for 180 minutes across completed sessions.", symbol: "clock",
                 current: minutes, goal: 180)
        ]
    }
}
