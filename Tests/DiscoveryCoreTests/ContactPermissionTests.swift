import Foundation
import Testing
import EmulatorTestSupport
@testable import NexusDiscoveryCore

@MainActor
struct ContactPermissionTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func recipientConsentProtectsPrivateProfilesMessagesAndClearHistory() async throws {
        func participant() async throws -> FirebaseDirectMessages {
            let client = FirebaseIdentityService()
            let identity = try await client.register(email: "connection-\(UUID())@example.test", password: UUID().uuidString)
            let service = FirebaseDirectMessages(account: client, viewer: identity.userID)
            try await service.openInbox()
            return service
        }
        let a = try await participant(), b = try await participant(), c = try await participant()
        let original = try await b.friendPrivacy()
        #expect(!original.messages && !original.profile && original.version == nil)
        var restricted = original
        restricted.messages = true
        restricted.profile = true
        let cards = FirebaseGamerCards(account: b.account)
        let prefs = try await FirebasePrivatePreferences(account: b.account).load()
        try await cards.save(GamerCard(handle: "demo_player"), share: true, previous: nil, preferences: prefs)
        try await b.savePrivacy(restricted)
        let restored = try await b.friendPrivacy()
        #expect(restored.messages && restored.profile && restored.version != nil)
        await #expect(throws: CaseServiceIssue.self) { try await b.savePrivacy(original) }
        let other = FirebaseGamerCards(account: a.account)
        await #expect(throws: CaseServiceIssue.self) { try await other.read(b.viewer) }
        await #expect(throws: CaseServiceIssue.denied) { try await a.send(id: UUID(), to: b.viewer, body: "Hidden") }
        try await a.invite(b.viewer)
        let inbound = try #require(try await b.invitations().first)
        #expect(inbound.sender == a.viewer && inbound.recipient == b.viewer && !inbound.accepted)
        #expect(try await c.invitations().isEmpty)
        await #expect(throws: CaseServiceIssue.self) { try await b.invite(a.viewer) }
        await #expect(throws: CaseServiceIssue.denied) { try await a.respond(to: inbound, accept: true) }
        await #expect(throws: CaseServiceIssue.denied) { try await c.respond(to: inbound, accept: true) }
        await #expect(throws: CaseServiceIssue.denied) { try await a.send(id: UUID(), to: b.viewer, body: "Pending") }
        try await b.respond(to: inbound, accept: true)
        let active = try #require(try await a.invitations().first)
        #expect(active.accepted && active.version != inbound.version)
        #expect(try await other.read(b.viewer)?.card.handle == "demo_player")
        try await a.send(id: UUID(), to: b.viewer, body: "First public match")
        let before = try await b.page(peer: a.viewer)
        #expect(before.count == 1)
        let workspace = FirebaseWorkspaceModel(account: b.account)
        await workspace.perform { await workspace.refreshAccountAccess(); return nil }?.value
        #expect(workspace.identity?.userID == b.viewer)
        let prior = workspace.inboxRevision
        workspace.conversationCleared(by: a.viewer)
        #expect(workspace.inboxRevision == prior)
        try await b.clearConversation(with: a.viewer)
        workspace.conversationCleared(by: b.viewer)
        #expect(workspace.inboxRevision != prior)
        let cutoff = try await b.clearDates()
        #expect(try await a.clearDates().isEmpty)
        #expect(try await a.clearDate(for: b.viewer) == nil)
        #expect(try await b.clearDate(for: a.viewer) == cutoff[a.viewer])
        #expect(try await a.page(peer: b.viewer).count == 1)
        try await a.send(id: UUID(), to: b.viewer, body: "New invitation")
        let history = try await ConnectedMessageHistory().loading(more: false) { _ in try await b.page(peer: a.viewer) }
        #expect(history.visible(to: b.viewer, cleared: cutoff).map(\.body) == ["New invitation"])
        #expect(history.threads(for: b.viewer, cleared: cutoff).count == 1)
        try await b.setBlocked(true, peer: a.viewer)
        #expect(try await b.blockedPlayers() == [a.viewer])
        #expect(try await a.blockedPlayers().isEmpty)
        await #expect(throws: CaseServiceIssue.denied) { try await a.send(id: UUID(), to: b.viewer, body: "Blocked") }
        await #expect(throws: CaseServiceIssue.self) { try await other.read(b.viewer) }
        try await b.setBlocked(false, peer: a.viewer)
        #expect(try await b.blockedPlayers().isEmpty)
        try await a.respond(to: active, accept: false)
        #expect(try await b.invitations().isEmpty)
        await #expect(throws: CaseServiceIssue.denied) { try await a.send(id: UUID(), to: b.viewer, body: "Removed") }
        try await a.invite(b.viewer)
        let again = try #require(try await b.invitations().first)
        await #expect(throws: CaseServiceIssue.self) { try await a.respond(to: active, accept: false) }
        try await b.respond(to: again, accept: false)
        #expect(try await a.invitations().isEmpty)
    }
}
