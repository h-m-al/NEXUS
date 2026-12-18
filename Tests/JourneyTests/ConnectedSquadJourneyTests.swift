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
        #expect(requests.last?.url?.path.contains("/squadLounges/" + LoungeRoom.squad(squad).id + "/presence/member.json") == true)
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
        await #expect(throws: CaseServiceIssue.invalidInput("Join this squad before opening its lounge.")) {
            try await lounge.membership(room: room)
        }
        #expect(try await rosters[winner].leave(squad.id, lounge: room).count == 1)
        #expect(try await rosters[waiting].join(squad.id) == .init(count: 2, joined: true))
        #expect(try await rosters[0].roster(squad.id).count == 2)
        _ = try await rosters[waiting].leave(squad.id, lounge: room)
        #expect(try await rosters[0].leave(squad.id, lounge: room).count == 0)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"))
    func fullSquadQueuesAndPromotesInOrderAcrossAccountsAndReloads() async throws {
        let squad = try #require(GameLobby.samples.first { $0.id == "val-scrim" })
        let lounge = LoungeRoom.squad(squad).id
        var players: [FirebaseSquadMembership] = []
        for _ in 0..<(squad.capacity + 3) {
            let account = FirebaseIdentityService(configuration: .emulator)
            _ = try await account.register(email: "queue-\(UUID().uuidString)@example.test", password: UUID().uuidString)
            players.append(FirebaseSquadMembership(account: account))
        }
        for player in players.prefix(squad.capacity) { _ = try await player.join(squad.id) }
        let first = players[squad.capacity], second = players[squad.capacity + 1], third = players[squad.capacity + 2]
        #expect(try await first.wait(squad.id).position == 1)
        #expect(try await second.wait(squad.id).position == 2)
        #expect(try await first.wait(squad.id).position == 1)
        #expect(try await third.wait(squad.id).position == 3)
        #expect(try await second.withdraw(squad.id).position == nil)
        #expect(try await third.roster(squad.id).position == 2)
        _ = try await players[0].leave(squad.id, lounge: lounge)
        let promoted = try await first.roster(squad.id)
        #expect(promoted.joined && promoted.position == nil && promoted.count == squad.capacity)
        #expect(try await third.roster(squad.id).position == 1)
        _ = try await first.leave(squad.id, lounge: lounge)
        #expect(try await third.roster(squad.id).joined)
        _ = try await third.leave(squad.id, lounge: lounge)
        for player in players[1..<squad.capacity] { _ = try await player.leave(squad.id, lounge: lounge) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"))
    func playerCreatesSquadAndAnotherAccountFindsAndJoinsItsProtectedLounge() async throws {
        let host = FirebaseIdentityService(configuration: .emulator)
        let peer = FirebaseIdentityService(configuration: .emulator)
        let hostIdentity = try await host.register(email: "host-\(UUID().uuidString)@example.test", password: UUID().uuidString)
        _ = try await peer.register(email: "guest-\(UUID().uuidString)@example.test", password: UUID().uuidString)
        let draft = SquadDraft(title: "Night rotations", goal: "Practise the back-post recovery", game: .rocketLeague,
                               rank: .gold, language: .arabic, style: .competitive, capacity: 2)
        let lobby = try draft.lobby(host: hostIdentity.userID)
        let room = LoungeRoom.squad(lobby).id
        let listing = ConnectedSquadListing(id: lobby.id, ownerUID: lobby.host, title: lobby.title, goal: lobby.goal,
            game: lobby.game.rawValue, rank: lobby.rank.rawValue, language: lobby.language.rawValue, style: lobby.style.rawValue, capacity: lobby.capacity)
        let ownerDirectory = FirebaseSquadDirectory(account: host)
        let guestDirectory = FirebaseSquadDirectory(account: peer)
        try await ownerDirectory.create(listing)
        try await ownerDirectory.create(listing)
        #expect(try await ownerDirectory.joinedIDs() == [lobby.id])
        #expect(try await guestDirectory.joinedIDs().isEmpty)
        #expect(try await guestDirectory.listings().contains(listing))
        let prefs = SquadPreferences().matching
        var filters = LobbyFilters(search: "back-post recovery", game: .rocketLeague, rank: .gold, language: .arabic, style: .competitive)
        #expect(LobbyMatch.catalog(using: prefs, additional: [lobby], filters: filters).map(\.id) == [lobby.id])
        filters.rank = .bronze
        #expect(LobbyMatch.catalog(using: prefs, additional: [lobby], filters: filters).isEmpty)
        #expect(LobbyMatch.catalog(using: prefs, additional: [lobby], filters: LobbyFilters()).contains { $0.id == lobby.id })
        let guest = FirebaseSquadMembership(account: peer)
        let voice = FirebaseLoungeService(account: peer)
        await #expect(throws: CaseServiceIssue.invalidInput("Join this squad before opening its lounge.")) {
            try await voice.setJoined(true, room: room)
        }
        #expect(try await guest.firstAvailable(in: [(lobby.id, lobby.capacity)]) == lobby.id)
        #expect(try await guest.join(lobby.id).count == 2)
        #expect(try await guestDirectory.joinedIDs() == [lobby.id])
        try await voice.setJoined(true, room: room)
        #expect(try await voice.membership(room: room).joined)
        _ = try await guest.leave(lobby.id, lounge: room)
        _ = try await FirebaseSquadMembership(account: host).leave(lobby.id, lounge: room)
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
