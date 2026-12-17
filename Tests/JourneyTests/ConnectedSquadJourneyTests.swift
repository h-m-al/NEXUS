import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import NexusDiscoveryCore
@testable import NexusCommunityCore

@Suite @MainActor
struct ConnectedSquadJourneyTests {
    @Test func aFailedLoungeLeavePreservesTheSquadSeatForRetry() async throws {
        var requests: [URLRequest] = []
        let client = FirebaseIdentityService { request in
            requests.append(request)
            if request.url?.path.hasSuffix("accounts:signInWithPassword") == true {
                return (Data(#"{"localId":"member","idToken":"fake"}"#.utf8), 200)
            }
            throw URLError(.timedOut)
        }
        _ = try await client.signIn(email: "member@example.test", password: "unused-pw")
        let squad = try #require(GameLobby.samples.first)
        await #expect(throws: IdentityIssue.unavailable) {
            try await FirebaseSquadMembership(account: client).leave(squad.id, lounge: LoungeRoom.squad(squad).id)
        }
        #expect(requests.count == 2)
        #expect(requests.last?.httpMethod == "DELETE")
        #expect(requests.last?.url?.path.contains("/loungePresence/" + LoungeRoom.squad(squad).id + "/member.json") == true)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"))
    func emulatorAwardsOneFinalSeatAndClearsLoungeMembershipBeforeReleasingIt() async throws {
        let squad = try #require(GameLobby.samples.first { $0.id == "rl-doubles" })
        let room = LoungeRoom.squad(squad).id
        let clients = [FirebaseIdentityService(configuration: .emulator), FirebaseIdentityService(configuration: .emulator),
                       FirebaseIdentityService(configuration: .emulator)]
        for client in clients {
            _ = try await client.register(email: "squad-\(UUID().uuidString)@example.test", password: UUID().uuidString)
        }
        let rosters = clients.map { FirebaseSquadMembership(account: $0) }
        #expect(try await rosters[0].join(squad.id).count == 1)
        #expect(try await rosters[0].join(squad.id).count == 1)
        async let second = compete(rosters[1], for: squad.id)
        async let third = compete(rosters[2], for: squad.id)
        let accepted = try await [second, third]
        try #require(accepted.filter { $0 }.count == 1)
        let winner = accepted[0] ? 1 : 2
        let waiting = accepted[0] ? 2 : 1
        try #require(try await rosters[winner].roster(squad.id) == .init(count: squad.capacity, joined: true))
        #expect(try await rosters[waiting].roster(squad.id) == .init(count: squad.capacity, joined: false))
        let lounge = FirebaseLoungeService(account: clients[winner])
        try await lounge.setJoined(true, room: room)
        #expect(try await lounge.membership(room: room).joined)
        #expect(try await rosters[winner].leave(squad.id, lounge: room) == .init(count: 1, joined: false))
        #expect(try await !lounge.membership(room: room).joined)
        #expect(try await rosters[winner].leave(squad.id, lounge: room).count == 1)
        #expect(try await rosters[waiting].join(squad.id) == .init(count: 2, joined: true))
        #expect(try await rosters[0].roster(squad.id).count == 2)
        _ = try await rosters[waiting].leave(squad.id, lounge: room)
        #expect(try await rosters[0].leave(squad.id, lounge: room).count == 0)
    }

    private func compete(_ service: FirebaseSquadMembership, for id: String) async throws -> Bool {
        do {
            _ = try await service.join(id)
            return true
        } catch CaseServiceIssue.invalidInput {
            return false
        }
    }
}
