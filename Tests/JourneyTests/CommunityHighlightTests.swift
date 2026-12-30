import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import EmulatorTestSupport
@testable import NexusDiscoveryCore

@Suite @MainActor
struct CommunityHighlightTests {
    @Test func onlySavedActionsChangeBookmarkMembership() {
        var state = HighlightInteractions()
        state.set(.save, to: true, clipID: "val-retake")
        state.set(.save, to: true, clipID: "val-retake")
        state.set(.like, to: true, clipID: "val-retake")
        #expect(state.saved == ["val-retake"])
        state.set(.save, to: false, clipID: "val-retake")
        #expect(state.saved.isEmpty && state.liked == ["val-retake"])
    }

    @Test func limitsAndSharedMessageOnlyAcceptKnownAssetShapes() throws {
        let uuid = UUID().uuidString.lowercased()
        #expect(SharedHighlight.id(in: SharedHighlight.message(id: uuid, title: "Two touches")) == uuid)
        #expect(SharedHighlight.id(in: SharedHighlight.message(id: "../file", title: "Unknown")) == nil)
        #expect(SharedHighlight.id(in: "ordinary message") == nil)
        #expect(throws: CaseServiceIssue.self) { try FirebaseCommunityHighlights.checkMP4(Data("not a movie".utf8)) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_MEDIA"] == "1"), LocalFirebase())
    func restoredDraftIsPrivateEvenAfterAnInterruptedUploadAndRetry() async throws {
        let email = UUID().uuidString + "@example.test", password = UUID().uuidString
        let id = UUID(), key = id.uuidString.lowercased()
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bytes = try Data(contentsOf: root.appendingPathComponent("NEXUS/Features/Discovery/Media/val-retake.mp4"))
        var loseReply = true
        let a = FirebaseIdentityService(configuration: .emulator) { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 500
            if loseReply, request.httpMethod == "PUT", request.url?.port == 8787, status == 204 {
                loseReply = false
                throw URLError(.networkConnectionLost)
            }
            return (data, status)
        }
        let author = try await a.register(email: email, password: password)
        let b = FirebaseIdentityService(configuration: .emulator)
        _ = try await b.register(email: UUID().uuidString + "@example.test", password: UUID().uuidString)
        let creator = FirebaseCommunityHighlights(account: a)
        try await creator.saveDraft(id: id, title: "Late rotation", game: "VALORANT", allowComments: true, bytes: bytes)
        #expect(!loseReply)
        a.signOut()
        let reloaded = FirebaseIdentityService(configuration: .emulator)
        #expect(try await reloaded.signIn(email: email, password: password).userID == author.userID)
        let service = FirebaseCommunityHighlights(account: reloaded)
        let drafts = try await service.mine().filter { $0.id == key && $0.status == "draft" }
        #expect(drafts.count == 1)
        #expect(try await reloaded.highlightMedia(id: id) == bytes)
        await #expect(throws: CaseServiceIssue.denied) { _ = try await b.highlightMedia(id: id) }
        await #expect(throws: CaseServiceIssue.denied) { _ = try await FirebaseCommunityHighlights(account: b).clip(key) }
        await #expect(throws: CaseServiceIssue.self) {
            try await service.saveDraft(id: id, title: "Late rotation", game: "VALORANT", allowComments: true, bytes: bytes + Data([0]))
        }
        try await service.submit(id: id, title: "Late rotation", game: "VALORANT", allowComments: true, bytes: bytes)
        #expect(try await service.clip(key).status == "pending")
        await #expect(throws: CaseServiceIssue.denied) { _ = try await b.highlightMedia(id: id) }
        await #expect(throws: CaseServiceIssue.conflict) {
            try await service.saveDraft(id: id, title: "Late rotation", game: "VALORANT", allowComments: true, bytes: bytes)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_MEDIA"] == "1"), LocalFirebase())
    func submitReviewPlayDiscussShareAndRestore() async throws {
        let password = "local-example-98413"
        func player() async throws -> (FirebaseIdentityService, String, String) {
            let client = FirebaseIdentityService(configuration: .emulator)
            let email = "feed-\(UUID().uuidString)@example.test"
            let who = try await client.register(email: email, password: password)
            return (client, who.userID, email)
        }
        let (author, authorID, authorEmail) = try await player()
        let (reader, readerID, readerEmail) = try await player()
        let (reviewer, moderatorID, moderatorEmail) = try await player()
        let creator = FirebaseCommunityHighlights(account: author)
        let feed = FirebaseCommunityHighlights(account: reader)
        let review = FirebaseCommunityHighlights(account: reviewer)
        let id = UUID(), key = id.uuidString.lowercased()
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("NEXUS/Features/Discovery/Media/val-retake.mp4"))
        let room = "clip-" + UUID().uuidString
        let host = FirebaseLoungeService(account: author)
        try await host.setJoined(true, room: room)
        try await creator.submit(id: id, title: "Final retake", game: "VALORANT", allowComments: true, lounge: room, bytes: data)
        try await creator.submit(id: id, title: "Final retake", game: "VALORANT", allowComments: true, lounge: room, bytes: data)
        var changed = data
        changed.append(0)
        await #expect(throws: CaseServiceIssue.self) {
            try await creator.submit(id: id, title: "Final retake", game: "VALORANT", allowComments: true, lounge: room, bytes: changed)
        }
        #expect(try await creator.mine().filter { $0.id == key }.count == 1)
        #expect(try await !feed.approved().contains { $0.id == key })
        await #expect(throws: CaseServiceIssue.denied) { _ = try await reader.highlightMedia(id: id) }
        let pending = try await creator.clip(key)
        #expect(try await creator.profileHighlights(owner: authorID).isEmpty)
        await #expect(throws: CaseServiceIssue.denied) { try await creator.decide(pending, approve: true) }

        var grant = URLRequest(url: URL(string: "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/projects/demo-nexus/accounts:update")!)
        grant.httpMethod = "POST"; grant.setValue("Bearer owner", forHTTPHeaderField: "Authorization")
        grant.setValue("application/json", forHTTPHeaderField: "Content-Type")
        grant.httpBody = try JSONSerialization.data(withJSONObject: ["localId": moderatorID, "customAttributes": #"{"moderator":true}"#])
        let (_, status) = try await URLSession.shared.data(for: grant)
        try #require((status as? HTTPURLResponse)?.statusCode == 200)
        reviewer.signOut()
        _ = try await reviewer.signIn(email: moderatorEmail, password: password)
        #expect(try await review.pending().contains { $0.id == key })
        await #expect(throws: CaseServiceIssue.denied) { try await feed.reviewPage(oldestFirst: false) }
        for order in [false, true] {
            let page = try await review.reviewPage(oldestFirst: order)
            #expect(page.clips.contains { $0.id == key && $0.revision == pending.revision })
            #expect(page.clips.allSatisfy { $0.status == "pending" })
        }
        #expect(try await reviewer.highlightMedia(id: id) == data)
        #expect(pending.revision != nil)
        var stale = pending
        stale.revision = "2024-01-01T00:00:00.000000Z"
        await #expect(throws: CaseServiceIssue.self) { try await review.decide(stale, approve: true) }
        #expect(try await review.clip(key).status == "pending")
        await #expect(throws: CaseServiceIssue.self) { _ = try await reader.highlightMedia(id: id) }
        try await review.decide(pending, approve: true)
        await #expect(throws: CaseServiceIssue.self) { try await review.decide(pending, approve: false, feedback: "Racing decision") }
        #expect(try await feed.approved().contains { $0.id == key })
        #expect(try await reader.highlightMedia(id: id) == data)
        let published = try await feed.clip(key)
        let samples = try await feed.profileHighlights(owner: authorID)
        #expect(samples == [FirebaseCommunityHighlights.ProfileHighlight(id: key, title: "Final retake", game: "VALORANT")])
        #expect(try await feed.profileHighlights(owner: readerID).isEmpty)
        #expect(try await feed.liveLounge(for: published) == room)
        try await host.setJoined(false, room: room)
        #expect(try await feed.liveLounge(for: published) == nil)
        await #expect(throws: CaseServiceIssue.self) { _ = try await author.highlightMedia(id: id, bytes: data) }
        let comment = UUID()
        try await feed.comment(id: comment, clip: key, body: "Nice retake")
        try await feed.comment(id: comment, clip: key, body: "Nice retake")
        let rows = try await creator.comments(key)
        #expect(rows.count == 1 && rows.first?.author == readerID)
        await #expect(throws: CaseServiceIssue.denied) { try await creator.remove(comment: comment.uuidString.lowercased(), clip: key) }
        try await FirebaseHighlightReactions(account: reader).set(.save, to: true, clipID: key)
        let sender = FirebaseDirectMessages(account: reader, viewer: readerID)
        let inbox = FirebaseDirectMessages(account: author, viewer: authorID)
        try await sender.openInbox(); try await inbox.openInbox()
        let recipients = try await feed.recipients(creator: authorID)
        #expect(recipients.first?.id == authorID)
        let delivery = UUID()
        try await feed.share(published.entry, to: authorID, requestID: delivery)
        try await feed.share(published.entry, to: authorID, requestID: delivery)
        #expect(try await creator.recipients(creator: authorID).map(\.id) == [readerID])
        await #expect(throws: CaseServiceIssue.self) { try await feed.share(published.entry, to: readerID, requestID: UUID()) }
        author.signOut(); reader.signOut()
        _ = try await author.signIn(email: authorEmail, password: password)
        _ = try await reader.signIn(email: readerEmail, password: password)
        #expect(try await creator.mine().contains { $0.id == key && $0.status == "approved" })
        #expect(try await FirebaseHighlightReactions(account: reader).load().saved.contains(key))
        #expect(try await feed.comments(key).first?.body == "Nice retake")
        let thread = try await inbox.page(peer: readerID)
        #expect(thread.count == 1 && thread.first.map { SharedHighlight.id(in: $0.body) == key } == true)
        #expect(SharedHighlight.preview(try #require(thread.first).body) == "Highlight · Final retake")
        try await inbox.clearConversation(with: readerID)
        #expect(try await creator.recipients(creator: authorID).isEmpty)
        try await sender.invite(authorID)
        let accepted = try #require(try await inbox.invitations().first)
        try await inbox.respond(to: accepted, accept: true)
        #expect(try await creator.recipients(creator: authorID).map(\.id) == [readerID])
        try await inbox.setBlocked(true, peer: readerID)
        #expect(try await creator.recipients(creator: authorID).isEmpty)
        try await inbox.setBlocked(false, peer: readerID)
        let report = FirebaseCaseService(account: author)
        let moderator = FirebaseCaseService(account: reviewer)
        await #expect(throws: CaseServiceIssue.denied) {
            try await report.submitReport(id: UUID(), subject: "comment/" + key + "/" + comment.uuidString.lowercased(),
                                          reason: "Wrong author", evidence: "Not their message", reportedUID: moderatorID)
        }
        await #expect(throws: CaseServiceIssue.denied) {
            try await FirebaseCaseService(account: reader).submitReport(id: UUID(), subject: key, reason: "Wrong creator",
                                                                       evidence: "Not their clip", reportedUID: moderatorID)
        }
        let commentReport = UUID()
        try await report.submitReport(id: commentReport, subject: "comment/" + key + "/" + comment.uuidString.lowercased(),
                                      reason: "Review this comment", evidence: "Comment in the clip discussion", reportedUID: readerID)
        let flagged = try await moderator.record(.reports, id: commentReport.uuidString)
        #expect(ConnectedCase.ReportFilter.clips.includes(flagged))
        #expect(ConnectedCase.ReportFilter.users.includes(flagged))
        #expect(try await moderator.evidence(for: flagged) == .comment("Nice retake"))
        await #expect(throws: CaseServiceIssue.denied) { _ = try await report.evidence(for: flagged) }
        var wrongOwner = flagged
        wrongOwner.reportedUID = authorID
        await #expect(throws: CaseServiceIssue.self) { _ = try await moderator.evidence(for: wrongOwner) }
        let reviewedComment = try await moderator.content(for: flagged)
        // Even a reviewer cannot bypass the paired receipt with a bare DELETE.
        await #expect(throws: CaseServiceIssue.denied) {
            try await review.remove(comment: comment.uuidString.lowercased(), clip: key)
        }
        await #expect(throws: CaseServiceIssue.self) {
            _ = try await moderator.review(flagged, decision: "removed", note: "No inspection of this version")
        }
        #expect(try await creator.comments(key).count == 1)
        #expect(try await moderator.review(flagged, decision: "removed", note: "Comment removed after review.",
                                            inspected: reviewedComment) == "removed")
        await #expect(throws: CaseServiceIssue.self) {
            try await feed.comment(id: comment, clip: key, body: "Reposting this ID must fail")
        }
        #expect(try await creator.comments(key).isEmpty)
        #expect(try await report.record(.reports, id: commentReport.uuidString).status == "removed")
        let reused = UUID(), complaint = UUID()
        let reference = reused.uuidString.lowercased()
        try await feed.comment(id: reused, clip: key, body: "Initial comment")
        try await report.submitReport(id: complaint, subject: "comment/" + key + "/" + reference,
                                      reason: "Inspect this text", evidence: "Initial comment", reportedUID: readerID)
        let originalReport = try await moderator.record(.reports, id: complaint.uuidString)
        let original = try await moderator.content(for: originalReport)
        try await feed.remove(comment: reference, clip: key)
        try await feed.comment(id: reused, clip: key, body: "A different comment")
        await #expect(throws: CaseServiceIssue.conflict) {
            _ = try await moderator.review(originalReport, decision: "removed", note: "Stale removal attempt", inspected: original)
        }
        await #expect(throws: CaseServiceIssue.conflict) {
            _ = try await moderator.content(for: originalReport)
        }
        #expect(try await creator.comments(key).first?.body == "A different comment")
        #expect(try await report.record(.reports, id: originalReport.id).status == "pending")
        try await feed.remove(comment: reference, clip: key)
        let clipReport = UUID()
        try await FirebaseCaseService(account: reader).submitReport(id: clipReport, subject: key, reason: "Review clip",
                                                                   evidence: "The submitted MP4", reportedUID: authorID)
        let target = try await moderator.record(.reports, id: clipReport.uuidString)
        #expect(target.displaySubject == "Community clip")
        #expect(try await moderator.evidence(for: target) == .clip(title: "Final retake", id: key))
        await #expect(throws: CaseServiceIssue.self) {
            _ = try await moderator.review(target, decision: "removed", note: "Different case's evidence", inspected: reviewedComment)
        }
        let reviewedClip = try await moderator.content(for: target)
        #expect(try await moderator.review(target, decision: "removed", note: "Clip removed after review.",
                                            playerReason: .content, inspected: reviewedClip) == "removed")
        let notice = try #require(try await FirebasePlayerWarnings(account: author).page().notices.first)
        #expect(notice.message == "Content removed · Inappropriate content")
        #expect(try await !feed.approved().contains { $0.id == key })
        await #expect(throws: CaseServiceIssue.denied) { _ = try await reader.highlightMedia(id: id) }
        #expect(try await creator.clip(key).status == "removed")
        await #expect(throws: CaseServiceIssue.denied) { _ = try await feed.comments(key) }
        await #expect(throws: CaseServiceIssue.denied) {
            try await feed.comment(id: UUID(), clip: key, body: "Closed discussion")
        }
        #expect(try await feed.profileHighlights(owner: authorID).isEmpty)
        #expect(try await review.profileHighlights(owner: authorID).isEmpty)
        await #expect(throws: CaseServiceIssue.self) { try await feed.share(published.entry, to: authorID, requestID: UUID()) }

        let locked = UUID()
        try await creator.submit(id: locked, title: "Closed discussion", game: "MW4", allowComments: false, bytes: data)
        try await review.decide(try await review.clip(locked.uuidString.lowercased()), approve: true)
        await #expect(throws: CaseServiceIssue.self) { try await feed.comment(id: UUID(), clip: locked.uuidString.lowercased(), body: "Closed") }
        let publishedLocked = try await feed.clip(locked.uuidString.lowercased())
        #expect(try await reader.highlightMedia(id: locked) == data)
        await #expect(throws: CaseServiceIssue.denied) { try await feed.withdraw(publishedLocked) }
        try await creator.withdraw(publishedLocked)
        try await creator.withdraw(publishedLocked)
        #expect(try await creator.clip(publishedLocked.id).status == "withdrawn")
        await #expect(throws: CaseServiceIssue.denied) { _ = try await reader.highlightMedia(id: locked) }
        await #expect(throws: CaseServiceIssue.self) {
            try await creator.submit(id: locked, title: "Closed discussion", game: "MW4", allowComments: false, bytes: data)
        }
        let denied = UUID()
        try await creator.submit(id: denied, title: "Unreleased", game: "MW4", allowComments: true, bytes: data)
        let waiting = try await review.clip(denied.uuidString.lowercased())
        await #expect(throws: CaseServiceIssue.self) { try await review.decide(waiting, approve: false, feedback: "  ") }
        try await review.decide(waiting, approve: false, feedback: "Please remove personal information.")
        #expect(try await creator.clip(waiting.id).feedback == "Please remove personal information.")
        await #expect(throws: CaseServiceIssue.denied) { _ = try await feed.clip(waiting.id) }
        #expect(try await creator.clip(denied.uuidString.lowercased()).status == "rejected")
        await #expect(throws: CaseServiceIssue.denied) { _ = try await reader.highlightMedia(id: denied) }
        await #expect(throws: CaseServiceIssue.self) {
            try await creator.submit(id: denied, title: "Unreleased", game: "MW4", allowComments: true, bytes: data)
        }
        #expect(try await creator.clip(denied.uuidString.lowercased()).status == "rejected")
    }
}
