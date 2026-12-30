import Foundation

/// Exercises the same service as the signed-in Messages screen, using independent Auth sessions.
@main
struct FirebaseDirectMessageSmoke {
    @MainActor static func main() async throws {
        let player = FirebaseIdentityService(configuration: .emulator)
        let coach = FirebaseIdentityService(configuration: .emulator)
        let other = FirebaseIdentityService(configuration: .emulator)
        let suffix = UUID().uuidString
        let password = UUID().uuidString
        let email = "player-\(suffix)@example.test"
        let a = try await player.register(email: email, password: password).userID
        let b = try await coach.register(email: "coach-\(suffix)@example.test", password: password).userID
        let c = try await other.register(email: "other-\(suffix)@example.test", password: password).userID
        let sender = FirebaseDirectMessages(account: player, viewer: a)
        let recipient = FirebaseDirectMessages(account: coach, viewer: b)
        let stranger = FirebaseDirectMessages(account: other, viewer: c)
        let id = UUID()
        try await sender.openInbox()
        try await recipient.openInbox()
        try await stranger.openInbox()
        try await recipient.setAcceptsMessages(false)
        guard try await !recipient.acceptsMessages() else { throw CaseServiceIssue.invalidResponse }
        do {
            try await sender.send(id: id, to: b, body: "Private")
            throw CaseServiceIssue.invalidResponse
        } catch CaseServiceIssue.denied {}
        try await recipient.setAcceptsMessages(true)
        try await sender.send(id: id, to: b, body: "See you at practice")
        try await sender.send(id: id, to: b, body: "See you at practice")
        let conversation = try await recipient.page(peer: a)
        guard conversation.count == 1, let unread = conversation.first, unread.id == id.uuidString,
              unread.body == "See you at practice", unread.readAt == nil,
              try await sender.page().first?.readAt == nil else { throw CaseServiceIssue.invalidResponse }
        print("PASS Two signed-in accounts exchange a private message; retries produce a single unread item")
        guard try await stranger.page().isEmpty else { throw CaseServiceIssue.invalidResponse }
        do {
            _ = try await stranger.message(id: id.uuidString)
            throw CaseServiceIssue.invalidResponse
        } catch CaseServiceIssue.denied {}
        try await recipient.setBlocked(true, peer: a)
        guard try await recipient.isBlocked(a) else { throw CaseServiceIssue.invalidResponse }
        do {
            try await sender.send(id: UUID(), to: b, body: "Blocked")
            throw CaseServiceIssue.invalidResponse
        } catch CaseServiceIssue.denied {}
        do {
            try await recipient.markRead(unread)
            throw CaseServiceIssue.invalidResponse
        } catch CaseServiceIssue.denied {}
        try await recipient.setBlocked(false, peer: a)
        try await recipient.markRead(unread)
        let read = try await sender.message(id: id.uuidString)
        guard let firstRead = read.readAt else { throw CaseServiceIssue.invalidResponse }
        try await recipient.markRead(unread)
        let reply = UUID()
        try await recipient.send(id: reply, to: a, body: "Confirmed")
        print("PASS An outsider sees no messages; blocking prevents delivery and read receipts; unblocking restores both")
        player.signOut()
        let reopened = FirebaseIdentityService(configuration: .emulator)
        _ = try await reopened.signIn(email: email, password: password)
        let restored = FirebaseDirectMessages(account: reopened, viewer: a)
        let inbox = try await restored.page()
        guard inbox.count == 2, let newest = inbox.first, newest.id == reply.uuidString, newest.readAt == nil,
              inbox.last?.readAt == firstRead, inbox.last?.id == id.uuidString,
              try await restored.page(peer: b, after: newest).map(\.id) == [id.uuidString] else {
            throw CaseServiceIssue.invalidResponse
        }
        print("PASS A fresh sender session sees the original receipt time and the unread reply; conversation paging works")
        try await FirebaseCaseService(account: reopened).submitReport(id: UUID(), subject: "dm-" + reply.uuidString,
            reason: "Review this message", evidence: newest.body, reportedUID: newest.sender)
        do {
            _ = try await sender.page()
            throw CaseServiceIssue.invalidResponse
        } catch IdentityIssue.signInAgain {}
        print("PASS The recipient can report the message through the moderation service; the signed-out session cannot read")
    }
}
