import Testing
@testable import NexusDiscoveryCore

struct PlayerActivityTests {
    @Test func utcPrecisionBoundariesAndCommentPrivacy() {
        let stamps = ["2026-01-01T00:00:00Z", "2026-01-01T00:00:00.100Z",
                      "2026-01-01T00:00:00.100001Z", "2026-01-01T00:00:01Z"]
        let items = stamps.enumerated().map { index, stamp in
            CommunityHighlight(id: String(index), owner: "a", title: "Replay", game: "VALORANT",
                               allowComments: true, status: "approved", createdAt: stamp, lounge: nil)
        }
        let activity = PlayerActivity(viewer: "a", joined: [], uploads: items, bookings: [])
        #expect(activity.recentUploads.map(\.createdAt) == Array(stamps.reversed()))
        let comments = ["other", "a", "another", "other"].enumerated().map { index, author in
            CommunityComment(id: String(index), author: author, body: "Rotation", postedAt: stamps[index])
        }
        let labels = CommunityComment.displayNames(comments, viewer: "a")
        #expect(labels == ["a": "You", "other": "Player 1", "another": "Player 2"])
    }

    @Test func onlyThePlayersOwnDistinctCompletedRecordsCount() {
        func upload(_ id: String, _ user: String, _ status: String) -> CommunityHighlight {
            CommunityHighlight(id: id, owner: user, title: "Replay", game: "VALORANT", allowComments: true,
                status: status, createdAt: "2026-01-01T00:00:00Z", lounge: nil)
        }
        func session(_ id: String, _ user: String, _ status: String) -> ConnectedBooking {
            ConnectedBooking(id: id, coachUID: "coach", playerUID: user, slotID: "slot", startEpoch: 3600,
                minutes: 45, focus: "Review", status: status, createdAt: "2026-01-01T00:00:00Z")
        }
        let clip = upload("1", "a", "approved"), played = session("1", "a", "completed")
        let result = PlayerActivity(viewer: "a", joined: ["one", "two"],
            uploads: [clip,clip,upload("2","a","pending"),upload("3","b","approved")],
            bookings: [played,played,session("2","a","confirmed"),session("3","b","completed")])
        #expect(result.joinedSquads == 2)
        #expect(result.publishedClips == 1 && result.recentUploads.count == 2)
        #expect(result.completedSessions == 1 && result.completedMinutes == 45)
        #expect(result.recentSessions == [played])
        let none = PlayerActivity(viewer: "b", joined: [], uploads: [clip], bookings: [played])
        #expect(none.publishedClips == 0 && none.completedMinutes == 0 && none.recentUploads.isEmpty)
    }
}
