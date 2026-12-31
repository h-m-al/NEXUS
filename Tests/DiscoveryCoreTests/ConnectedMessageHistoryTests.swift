import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import EmulatorTestSupport
@testable import NexusDiscoveryCore

@MainActor
struct ConnectedMessageHistoryTests {
    @Test func onlyTheSenderGetsTheActualReadTimeAfterAcknowledgement() {
        let sent = Date(timeIntervalSince1970: 100)
        let opened = sent.addingTimeInterval(75)
        let item = ConnectedMessage(id: "one", sender: "a", recipient: "b", body: "Hello",
                                    sentAt: sent, serverTimestamp: "t", readAt: opened)
        #expect(item.readReceiptTime(for: "a") == opened)
        #expect(item.readReceiptTime(for: "b") == nil)
        #expect(item.readReceiptTime(for: "other") == nil)
        #expect(message(1).readReceiptTime(for: "a") == nil)
    }

    @Test func reopeningKeepsRetryIdentityAndLateDeliveriesNeverClearNewerDrafts() throws {
        var drafts = ConversationDrafts()
        drafts.edit("Focus", viewer: "a", peer: "b")
        let one = try #require(drafts.value(for: "a", peer: "b"))
        drafts.edit("Focus", viewer: "a", peer: "b")
        #expect(drafts.value(for: "a", peer: "b") == one)
        #expect(drafts.value(for: "b", peer: "a") == nil)
        drafts.edit("Private", viewer: "a", peer: "c")
        drafts.edit("Focus now", viewer: "a", peer: "b")
        drafts.delivered(id: one.id, viewer: "a", peer: "b")
        let two = try #require(drafts.value(for: "a", peer: "b"))
        #expect(two.id != one.id && two.text == "Focus now")
        drafts.delivered(id: two.id, viewer: "a", peer: "b")
        #expect(drafts.value(for: "a", peer: "b") == nil)
        #expect(drafts.value(for: "a", peer: "c")?.text == "Private")
        drafts.edit("Another account", viewer: "b", peer: "a")
        #expect(drafts.value(for: "a", peer: "c") == nil)
        #expect(ConnectedMessageHistory.Thread.isClosed("closed-\(UUID())"))
        #expect(!ConnectedMessageHistory.Thread.isClosed("closed-player"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func disconnectedChatReconcilesDeliveryBlockAndClearButNeverAcceptsAnUnsentMessage() async throws {
        enum Network { case connected, loseReply, offline }
        var network = Network.connected
        let client = FirebaseIdentityService(configuration: .emulator) { request in
            let writing = request.url?.absoluteString.hasSuffix(":commit") == true
            if writing && network == .offline { throw URLError(.notConnectedToInternet) }
            let (bytes, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 500
            if writing, code == 200, network == .loseReply {
                network = .connected
                throw URLError(.networkConnectionLost)
            }
            return (bytes, code)
        }
        let other = FirebaseIdentityService(configuration: .emulator)
        let a = try await client.register(email: UUID().uuidString + "@example.test", password: UUID().uuidString)
        let b = try await other.register(email: UUID().uuidString + "@example.test", password: UUID().uuidString)
        let sender = FirebaseDirectMessages(account: client, viewer: a.userID)
        let peer = FirebaseDirectMessages(account: other, viewer: b.userID)
        try await sender.openInbox()
        try await peer.openInbox()
        let id = UUID()
        network = .loseReply
        try await sender.send(id: id, to: b.userID, body: "Training at six")
        #expect(network == .connected)
        try await sender.send(id: id, to: b.userID, body: "Training at six")
        let received = try await peer.page(peer: a.userID, after: nil)
        #expect(received.count == 1 && received.first?.id == id.uuidString && received.first?.readAt == nil)
        network = .offline
        await #expect(throws: (any Error).self) { try await sender.send(id: UUID(), to: b.userID, body: "Should not arrive") }
        network = .loseReply
        try await sender.setBlocked(true, peer: b.userID)
        #expect(network == .connected)
        #expect(try await sender.isBlocked(b.userID))
        await #expect(throws: CaseServiceIssue.denied) { try await peer.send(id: UUID(), to: a.userID, body: "Blocked") }
        network = .loseReply
        try await sender.clearConversation(with: b.userID)
        #expect(network == .connected)
        #expect(try await sender.clearDate(for: b.userID) != nil)
        #expect(try await peer.clearDate(for: a.userID) == nil)
        #expect(try await peer.page(peer: a.userID, after: nil).count == 1)
    }

    private func message(_ n: Int) -> ConnectedMessage {
        ConnectedMessage(id: String(n), sender: "a", recipient: "b", body: String(n), sentAt: .distantPast,
                         serverTimestamp: "t", readAt: nil)
    }

    @Test func unsentThreadsArePrivateOrderedAndRemovedAfterSuccessfulDeliveryOrClearing() throws {
        var draft = ConversationDrafts()
        for peer in ["first", "blocked", "existing", "second", "closed-\(UUID())"] {
            draft.edit("Pending", viewer: "a", peer: peer)
        }
        draft.edit("   ", viewer: "a", peer: "blank")
        let skip: Set<String> = ["blocked","existing"]
        #expect(draft.unsentPeers(for: "a", excluding: skip) == ["second", "first"])
        #expect(draft.unsentPeers(for: "b", excluding: []) == [])
        let old = try #require(draft.value(for: "a", peer: "first"))
        draft.edit("Revised", viewer: "a", peer: "first")
        draft.delivered(id: old.id, viewer: "a", peer: "first")
        #expect(draft.unsentPeers(for: "a", excluding: skip) == ["first", "second"])
        let latest = try #require(draft.value(for: "a", peer: "first"))
        draft.delivered(id: latest.id, viewer: "a", peer: "first")
        draft.edit("", viewer: "a", peer: "second")
        #expect(draft.unsentPeers(for: "a", excluding: skip) == [])
        draft.edit("Private to b", viewer: "b", peer: "first")
        #expect(draft.unsentPeers(for: "a", excluding: []) == [])
        #expect(draft.unsentPeers(for: "b", excluding: []) == ["first"])
    }

    @Test func repeatedOrOversizedMessagePagesFailWithoutCorruptingLoadedHistory() async throws {
        let full = Array((101...140).reversed()).map(message)
        let history = try await ConnectedMessageHistory().loading(more: false) { _ in full }
        for invalid in [[message(3), message(3)], [full.last!], Array((42...82).reversed()).map(message)] {
            await #expect(throws: CaseServiceIssue.invalidResponse) {
                _ = try await history.loading(more: true) { _ in invalid }
            }
        }
        let latest = Array((180...219).reversed()).map(message)
        var calls = 0
        await #expect(throws: CaseServiceIssue.invalidResponse) {
            _ = try await history.loading(more: false) { _ in
                calls += 1
                guard calls <= 2 else { throw URLError(.badServerResponse) }
                return latest
            }
        }
        #expect(calls == 2 && history.messages == full)
        #expect(history.older == full.last)
        let retry = try await history.loading(more: true) { _ in [message(100)] }
        #expect(retry.messages.count == 41 && retry.older == nil)
    }

    @Test func anArchivedIdentityCannotTriggerUnreadBadgesReadsOrSends() async throws {
        let closed = "closed-\(UUID())"
        let incoming = ConnectedMessage(id: UUID().uuidString, sender: closed, recipient: "player",
                                        body: "History", sentAt: .now, serverTimestamp: "t", readAt: nil)
        let history = try await ConnectedMessageHistory().loading(more: false) { _ in [incoming] }
        let thread = try #require(history.threads(for: "player").first)
        #expect(thread.closed && !thread.unread)
        #expect(!incoming.canAcknowledge(by: "player", visible: true, foreground: true, blocked: false))
        let account = FirebaseIdentityService { _ in
            Issue.record("Archived peer reached the network")
            return (Data(),500)
        }
        let service = FirebaseDirectMessages(account: account, viewer: "player")
        await #expect(throws: CaseServiceIssue.denied) { try await service.markRead(incoming) }
        await #expect(throws: CaseServiceIssue.denied) { try await service.send(id: UUID(), to: closed, body: "Hi") }
    }

    @Test func onlyVisibleIncomingMessagesCanBeAcknowledgedInTheForeground() {
        let incoming = message(3)
        #expect(incoming.canAcknowledge(by: "b", visible: true, foreground: true, blocked: false))
        #expect(!incoming.canAcknowledge(by: "b", visible: false, foreground: true, blocked: false))
        #expect(!incoming.canAcknowledge(by: "b", visible: true, foreground: false, blocked: false))
        #expect(!incoming.canAcknowledge(by: "b", visible: true, foreground: true, blocked: true))
        #expect(!incoming.canAcknowledge(by: "a", visible: true, foreground: true, blocked: false))
        let read = ConnectedMessage(id: "r", sender: "a", recipient: "b", body: "OK",
                                    sentAt: .distantPast, serverTimestamp: "t", readAt: .now)
        #expect(!read.canAcknowledge(by: "b", visible: true, foreground: true, blocked: false))
    }

    @Test func inboxKeepsOneThreadPerPeerAndFindsUnreadMessagesBehindReplies() async throws {
        let sent = ConnectedMessage(id: "3", sender: "b", recipient: "a", body: "Reply", sentAt: .now,
                                    serverTimestamp: "t3", readAt: nil)
        let read = ConnectedMessage(id: "2", sender: "c", recipient: "b", body: "Hello", sentAt: .now,
                                    serverTimestamp: "t2", readAt: .now)
        let history = try await ConnectedMessageHistory().loading(more: false) { _ in [sent, read, message(1)] }
        let rows = history.threads(for: "b")
        #expect(rows.map(\.id) == ["a", "c"])
        #expect(rows.first?.latest == sent)
        #expect(rows.map(\.unread) == [true, false])
        #expect(history.threads(for: "other").isEmpty)
    }

    @Test func manualContactsRequireMailboxIDsAndExcludeClosedOrOwnAccounts() {
        for invalid in ["", "me", "a b", "person@example.test", "a/b", "closed-\(UUID())", String(repeating: "a", count: 129)] {
            #expect(!FirebaseDirectMessages.canAddress(invalid, from: "me"))
        }
        #expect(FirebaseDirectMessages.canAddress("peer_42-b", from: "me"))
    }

    @Test func readingAnOlderMessageReconcilesTheUnreadBadgeWithoutLosingPages() async throws {
        let first = (2...41).map { n in
            ConnectedMessage(id: String(n), sender: "b", recipient: "a", body: "Reply", sentAt: .now,
                             serverTimestamp: "sent", readAt: nil)
        }
        var history = try await ConnectedMessageHistory().loading(more: false) { _ in first }
        history = try await history.loading(more: true) { _ in [message(1)] }
        #expect(history.threads(for: "b").first?.unread == true)
        let opened = Date(timeIntervalSince1970: 123)
        let read = ConnectedMessage(id: "1", sender: "a", recipient: "b", body: "1",
                                    sentAt: .distantPast, serverTimestamp: "t", readAt: opened)
        history = try await history.loading(more: false, recheckReceipts: true) { $0 == nil ? first : [read] }
        #expect(history.messages.count == 41 && history.messages.last?.readAt == opened)
        #expect(history.threads(for: "b").first?.unread == false)
    }

    @Test func onlyVisibleOutstandingOlderReceiptsAreRecheckedForTheSender() async throws {
        let top = Array((4...43).reversed()).map(message)
        var history = try await ConnectedMessageHistory().loading(more: false) { _ in top }
        let incoming = ConnectedMessage(id: "3", sender: "b", recipient: "a", body: "3",
                                        sentAt: .distantPast, serverTimestamp: "t", readAt: nil)
        history = try await history.loading(more: true) { _ in [incoming, message(2), message(1)] }
        let opened = Date(timeIntervalSince1970: 555)
        let saved = ConnectedMessage(id: "2", sender: "a", recipient: "b", body: "2",
                                     sentAt: .distantPast, serverTimestamp: "t", readAt: opened)
        var requested = [String]()
        for _ in 0..<2 {
            history = try await history.checkingReceipts(viewer: "a", peer: "b", visible: ["4", "3", "2"]) { id in
                requested.append(id)
                return saved
            }
        }
        #expect(requested == ["2"])
        #expect(history.messages.count == 43 && history.messages[41].readReceiptTime(for: "a") == opened)
        #expect(history.messages[40].readAt == nil && history.messages[42].readAt == nil)
        await #expect(throws: CaseServiceIssue.invalidResponse) {
            _ = try await history.checkingReceipts(viewer: "a", peer: "b", visible: ["1"]) { _ in saved }
        }
    }

    @Test func reconnectPreservesHistoryAcrossMultipleMissedPagesAndFailedRetry() async throws {
        var store = Array((1...95).reversed()).map(message)
        var failAfterFirstPage = false
        func fetch(_ cursor: ConnectedMessage?) throws -> [ConnectedMessage] {
            if failAfterFirstPage, cursor != nil { throw URLError(.networkConnectionLost) }
            let start = cursor.flatMap { c in store.firstIndex { $0.id == c.id } }.map { $0 + 1 } ?? 0
            return Array(store.dropFirst(start).prefix(40))
        }
        var history = try await ConnectedMessageHistory().loading(more: false) { try fetch($0) }
        history = try await history.loading(more: true) { try fetch($0) }
        #expect(history.messages.count == 80)
        let cursor = history.older
        store = Array((1...190).reversed()).map(message)
        failAfterFirstPage = true
        await #expect(throws: URLError.self) {
            _ = try await history.loading(more: false) { try fetch($0) }
        }
        #expect(history.messages.count == 80)
        failAfterFirstPage = false
        history = try await history.loading(more: false) { try fetch($0) }
        #expect(history.messages.map(\.id) == Array((16...190).reversed()).map(String.init))
        #expect(history.older == cursor)
        history = try await history.loading(more: true) { try fetch($0) }
        #expect(history.messages == store)
        #expect(history.older == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func twoAccountsRecoverMissedMessagesInServerOrderAfterSignIn() async throws {
        let writer = FirebaseIdentityService(configuration: .emulator)
        let reader = FirebaseIdentityService(configuration: .emulator)
        let email = UUID().uuidString + "@example.test"
        let password = UUID().uuidString
        let a = try await writer.register(email: UUID().uuidString + "@example.test", password: UUID().uuidString)
        let b = try await reader.register(email: email, password: password)
        let outbox = FirebaseDirectMessages(account: writer, viewer: a.userID)
        let inbox = FirebaseDirectMessages(account: reader, viewer: b.userID)
        try await outbox.openInbox()
        try await inbox.openInbox()
        let ids = (0..<85).map { _ in UUID() }
        func send(_ range: Range<Int>) async throws {
            for n in range { try await outbox.send(id: ids[n], to: b.userID, body: "Practice update \(n)") }
        }
        func page(_ cursor: ConnectedMessage?) async throws -> [ConnectedMessage] {
            try await inbox.page(peer: a.userID, after: cursor)
        }
        try await send(0..<42)
        var history = try await ConnectedMessageHistory().loading(more: false, fetch: page)
        history = try await history.loading(more: true, fetch: page)
        #expect(history.messages.count == 42)
        reader.signOut()
        try await send(42..<85)
        _ = try await reader.signIn(email: email, password: password)
        history = try await history.loading(more: false, fetch: page)
        let first = try await page(nil)
        let second = try await page(first.last)
        let third = try await page(second.last)
        #expect(history.messages == first + second + third)
        #expect(Set(history.messages.map(\.id)) == Set(ids.map(\.uuidString)))
        #expect(history.older == nil)
    }
}
