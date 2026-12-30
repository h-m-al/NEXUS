import Foundation
import Testing
import EmulatorTestSupport
@testable import NexusDiscoveryCore

@Suite @MainActor struct HostedRoomTests {
    @Test func recentRoomsKeepTheEightNewestDistinctHostCodesOnly() {
        let ids = (0..<10).map { "host-000000000000000" + String($0) }
        let first = "host-aaaaaaaaaaaaaaaf"
        let raw = ["@rooms", "commons", "  " + first.uppercased(), first, "voice-rl-doubles",
                   "host-malformed", ids[0], ids[0]] + ids
        #expect(ManagedLounge.recentCodes(raw) == [first] + Array(ids.prefix(7)))
        #expect(ManagedLounge.recentCodes(["host-", "", "first-last"]).isEmpty)
    }

    @Test func reservedCodesDoNotCaptureOrdinaryOrSquadLounges() throws {
        let room = try ManagedLounge.draft(title: "  Mechanics night  ", owner: "owner")
        #expect(ManagedLounge.recognizes(room.id))
        #expect(ManagedLounge.normalize("  " + room.id.uppercased()) == room.id)
        #expect(ManagedLounge.normalize("Case-Sensitive") == "Case-Sensitive")
        #expect(!ManagedLounge.recognizes("voice-rl-doubles"))
        #expect(!ManagedLounge.recognizes("@rooms"))
        #expect(room.title == "Mechanics night")
        for bad in ["", "  ", "a", "x\nya", String(repeating: "x", count: 49)] {
            #expect(throws: CaseServiceIssue.self) { try ManagedLounge.draft(title: bad, owner: "owner") }
        }
        var locked = room
        locked.state = .locked
        #expect(locked.canEnter("owner") && !locked.canEnter("guest"))
        locked.state = .closed
        #expect(!locked.canEnter("owner"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func hostControlsEnforceMembershipAndRetireTheRoomForAllClients() async throws {
        let host = FirebaseIdentityService(), guest = FirebaseIdentityService(), other = FirebaseIdentityService()
        func register(_ service: FirebaseIdentityService) async throws -> String {
            try await service.register(email: "room-\(UUID())@example.test", password: UUID().uuidString).userID
        }
        let owner = try await register(host)
        let visitor = try await register(guest)
        _ = try await register(other)
        let directory = FirebaseRoomDirectory(account: host)
        let room = try ManagedLounge.draft(title: "Passing practice", owner: owner)
        let h = FirebaseLoungeService(account: host), g = FirebaseLoungeService(account: guest)
        let stranger = FirebaseLoungeService(account: other)
        await #expect(throws: CaseServiceIssue.denied) { try await g.setJoined(true, room: room.id) }
        #expect(try await directory.create(room) == room)
        #expect(try await FirebaseRoomDirectory(account: guest).resolve(room.id.uppercased()) == room)
        try await h.setJoined(true, room: room.id)
        try await g.setJoined(true, room: room.id)
        let locked = try await directory.setState(.locked, for: room)
        #expect(locked.revision == room.revision + 1)
        // A delayed creation retry cannot undo the host’s lock. A duplicate lock
        // confirming the same revision may succeed without another write.
        await #expect(throws: CaseServiceIssue.conflict) { try await directory.create(room) }
        #expect(try await directory.setState(.locked, for: room) == locked)
        #expect(try await directory.resolve(room.id) == locked)
        #expect(try await g.membership(room: room.id).joined)
        await #expect(throws: CaseServiceIssue.denied) { try await stranger.setJoined(true, room: room.id) }
        let packet: [String: Any] = ["session": UUID().uuidString.lowercased(), "state": "ready"]
        _ = try await g.voiceSignal(room: room.id, peer: owner, writing: packet)
        try await directory.remove(visitor, from: locked)
        #expect(try await !g.membership(room: room.id).joined)
        await #expect(throws: CaseServiceIssue.denied) { try await g.setJoined(true, room: room.id) }
        await #expect(throws: CaseServiceIssue.denied) {
            _ = try await g.voiceSignal(room: room.id, peer: owner, writing: packet)
        }
        let opened = try await directory.setState(.open, for: locked)
        await #expect(throws: CaseServiceIssue.conflict) { try await directory.setState(.closed, for: locked) }
        #expect(try await directory.resolve(room.id) == opened)
        try await g.setJoined(true, room: room.id)
        #expect(try await h.membership(room: room.id).count == 2)
        let closed = try await directory.setState(.closed, for: opened)
        #expect(closed.state == .closed)
        #expect(try await FirebaseRoomDirectory(account: guest).resolve(room.id).state == .closed)
        await #expect(throws: CaseServiceIssue.denied) { try await g.setJoined(true, room: room.id) }
        await #expect(throws: CaseServiceIssue.denied) { try await directory.setState(.open, for: locked) }
    }
}
