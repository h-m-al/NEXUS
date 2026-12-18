import Foundation
import Testing
@testable import NexusDiscoveryCore

@MainActor
struct ConnectedMessageHistoryTests {
    private func message(_ n: Int) -> ConnectedMessage {
        ConnectedMessage(id: String(n), sender: "a", recipient: "b", body: String(n), sentAt: .distantPast,
                         serverTimestamp: "t", readAt: nil)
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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"))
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
