import Foundation
import Testing
@testable import NexusDiscoveryCore

@Suite @MainActor
struct LoungeVoiceSignalTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"))
    func joinedPlayersExchangeSetupAndLeavingRevokesAccess() async throws {
        let room = "voice-" + UUID().uuidString
        let alice = FirebaseIdentityService(configuration: .emulator)
        let bob = FirebaseIdentityService(configuration: .emulator)
        let a = try await alice.register(email: UUID().uuidString + "@example.test", password: UUID().uuidString)
        let b = try await bob.register(email: UUID().uuidString + "@example.test", password: UUID().uuidString)
        let first = FirebaseLoungeService(account: alice)
        let second = FirebaseLoungeService(account: bob)
        let id = UUID().uuidString.lowercased()
        let ready = ["session": id, "state": "ready"]
        await #expect(throws: CaseServiceIssue.denied) {
            _ = try await first.voiceSignal(room: room, peer: b.userID, writing: ready)
        }
        try await first.setJoined(true, room: room)
        try await second.setJoined(true, room: room)
        _ = try await first.voiceSignal(room: room, peer: b.userID, writing: ready)
        let received = try await second.voiceSignal(room: room, peer: a.userID) as? [String: Any]
        #expect(received?["session"] as? String == id)
        #expect(received?["stamp"] is NSNumber)
        try await second.setJoined(false, room: room)
        await #expect(throws: CaseServiceIssue.denied) { _ = try await first.voiceSignal(room: room, peer: b.userID) }
        _ = try await first.voiceSignal(room: room, peer: b.userID, writing: ["session":id,"state":"ended"])
    }
}
