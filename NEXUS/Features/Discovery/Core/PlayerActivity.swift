import Foundation

/// Summarize the signed-in player's own records. A seat is not a played
/// match and scheduled minutes are not counted as completed coaching.
nonisolated struct PlayerActivity: Equatable {
    let joinedSquads: Int
    let publishedClips: Int
    let completedSessions: Int
    let completedMinutes: Int
    let recentUploads: [CommunityHighlight]
    let recentSessions: [ConnectedBooking]

    init(viewer: String, joined: Set<String>, uploads: [CommunityHighlight], bookings: [ConnectedBooking]) {
        joinedSquads = joined.count
        var items = Set<String>()
        let clips = uploads.filter { $0.owner == viewer && items.insert($0.id).inserted }
        publishedClips = clips.filter { $0.status == "approved" }.count
        recentUploads = Array(clips.sorted { (HighlightTime.key($0.createdAt), $0.id) > (HighlightTime.key($1.createdAt), $1.id) }.prefix(5))
        items.removeAll()
        let finished = bookings.filter {
            $0.playerUID == viewer && $0.status == "completed" && items.insert($0.id).inserted
        }
        completedSessions = finished.count
        completedMinutes = finished.reduce(0) { $0 + $1.minutes }
        recentSessions = Array(finished.sorted { ($0.startEpoch, $0.id) > ($1.startEpoch, $1.id) }.prefix(5))
    }

    @MainActor static func load(account: FirebaseIdentityService, viewer: String) async throws -> Self {
        guard account.identity?.userID == viewer else { throw IdentityIssue.signInAgain }
        let joined = try await FirebaseSquadDirectory(account: account).joinedIDs()
        let uploads = try await FirebaseCommunityHighlights(account: account).mine()
        let sessions = try await FirebaseBookingService(account: account).sessions(asCoach: false)
        try Task.checkCancellation()
        guard account.identity?.userID == viewer else { throw IdentityIssue.signInAgain }
        return Self(viewer: viewer, joined: joined, uploads: uploads, bookings: sessions)
    }
}
