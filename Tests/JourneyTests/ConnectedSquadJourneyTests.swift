import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import EmulatorTestSupport
@testable import NexusDiscoveryCore
@testable import NexusCommunityCore

@Suite @MainActor
struct ConnectedSquadJourneyTests {
    @Test func rankedSearchUsesBoundedBatchesAndRejectsAmbiguousAvailability() async throws {
        let prefix = FirebaseConfiguration.emulator.databaseName + "/documents/squadRosters/"
        let ranked = [("rl-doubles", 2), ("val-retakes", 5), ("ow-dive", 5), ("apex-route", 3),
                      ("val-scrim", 5), ("rl-rotations", 3), ("squad-" + UUID().uuidString, 4)]
        var mode = "normal"
        var batches: [[String]] = []
        var gets = 0
        let client = FirebaseIdentityService { request in
            if request.url?.path.hasSuffix("accounts:signInWithPassword") == true {
                return (Data(#"{"localId":"searcher","idToken":"fake"}"#.utf8), 200)
            }
            func document(_ name: String, _ count: Int) -> [String: Any] {
                let people = (0..<count).map { ["stringValue": "member\($0)"] }
                return ["name": name, "updateTime": "v1", "fields": ["members": ["arrayValue": ["values": people]]]]
            }
            if request.url?.path.hasSuffix("/squadRosters/rl-doubles") == true {
                gets += 1
                let top = document(prefix + "rl-doubles", mode == "one" ? 1 : 2)
                return (try JSONSerialization.data(withJSONObject: top), 200)
            }
            guard request.url?.path.hasSuffix("documents:batchGet") == true,
                  request.httpMethod == "POST", let body = request.httpBody,
                  let paths = try JSONDecoder().decode([String: [String]].self, from: body)["documents"] else {
                throw CaseServiceIssue.invalidResponse
            }
            batches.append(paths)
            if mode == "denied" { return (Data(), 403) }
            var rows: [[String: Any]] = paths.reversed().map { path in
                let id = String(path.dropFirst(prefix.count))
                if mode == "full", let capacity = FirebaseSquadCatalog.capacities[id] {
                    return ["found": document(path, capacity)]
                }
                return ["missing": path]
            }
            if mode == "short" { rows.removeLast() }
            if mode == "duplicate" { rows[0] = rows[1] }
            if mode == "wrong" { rows[0] = ["missing": prefix + "unrequested"] }
            if mode == "both" { rows[0]["found"] = document(paths.last!, 1) }
            return (try JSONSerialization.data(withJSONObject: rows), 200)
        }
        _ = try await client.signIn(email: "searcher@example.test", password: "unused-pw")
        let search = FirebaseSquadMembership(account: client)
        mode = "one"
        #expect(try await search.firstAvailable(in: ranked) == "rl-doubles")
        #expect(gets == 1 && batches.isEmpty)
        mode = "normal"
        #expect(try await search.firstAvailable(in: ranked) == "val-retakes")
        #expect(batches == [ranked.dropFirst().prefix(5).map { prefix + $0.0 }])
        batches.removeAll()
        mode = "full"
        #expect(try await search.firstAvailable(in: ranked) == ranked.last?.0)
        #expect(batches.map(\.count) == [5, 1])
        #expect(try await search.firstAvailable(in: Array(ranked.dropLast())) == nil)
        for problem in ["short", "duplicate", "wrong", "both"] {
            mode = problem
            await #expect(throws: CaseServiceIssue.invalidResponse) {
                try await search.firstAvailable(in: ranked)
            }
        }
        mode = "denied"
        await #expect(throws: CaseServiceIssue.denied) { try await search.firstAvailable(in: ranked) }
        await #expect(throws: CaseServiceIssue.invalidResponse) {
            try await search.firstAvailable(in: [("rl-doubles", 3)])
        }
    }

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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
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
        // A full squad remains available to a current member, never as an open
        // seat to a waiting player. Resolve a real mixed batch in ranked order.
        let otherID = "squad-" + UUID().uuidString
        let owner = try #require(players[0].account.identity?.userID)
        let other = ConnectedSquadListing(id: otherID, ownerUID: owner, title: "Practice group", goal: "Compare rotations",
            game: "Rocket League", rank: "Gold", language: "English", style: "Casual", capacity: 3)
        try await FirebaseSquadDirectory(account: players[0].account).create(other)
        let choices = [(squad.id, squad.capacity), (otherID, 3), ("ow-dive", 5)]
        #expect(try await players[0].firstAvailable(in: choices) == squad.id)
        #expect(try await first.firstAvailable(in: choices) == otherID)
        #expect(try await third.firstAvailable(in: [(squad.id, squad.capacity)]) == nil)
        _ = try await players[0].leave(otherID, lounge: "voice-" + otherID)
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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func playerCreatesSquadAndAnotherAccountFindsAndJoinsItsProtectedLounge() async throws {
        let host = FirebaseIdentityService(configuration: .emulator)
        let peer = FirebaseIdentityService(configuration: .emulator)
        let hostIdentity = try await host.register(email: "host-\(UUID().uuidString)@example.test", password: UUID().uuidString)
        _ = try await peer.register(email: "guest-\(UUID().uuidString)@example.test", password: UUID().uuidString)
        let draft = SquadDraft(title: "Night rotations", goal: "Practise the back-post recovery", game: .rocketLeague,
                               rank: .gold, language: .arabic, style: .competitive, capacity: 2, region: .bahrain)
        let lobby = try draft.lobby(host: hostIdentity.userID)
        let room = LoungeRoom.squad(lobby).id
        let listing = ConnectedSquadListing(id: lobby.id, ownerUID: lobby.host, title: lobby.title, goal: lobby.goal,
            game: lobby.game.rawValue, rank: lobby.rank.rawValue, language: lobby.language.rawValue, style: lobby.style.rawValue, capacity: lobby.capacity, region: lobby.region?.rawValue)
        let ownerDirectory = FirebaseSquadDirectory(account: host)
        let guestDirectory = FirebaseSquadDirectory(account: peer)
        try await ownerDirectory.create(listing)
        try await ownerDirectory.create(listing)
        #expect(try await ownerDirectory.joinedIDs() == [lobby.id])
        #expect(try await guestDirectory.joinedIDs().isEmpty)
        #expect(try await guestDirectory.listings().contains(listing))
        #expect(try await guestDirectory.listing(lobby.id).region == "Bahrain")
        #expect(LobbyFilters(search: "Bahrain Arabic", region: .bahrain).matches(lobby, joinedIDs: []))
        #expect(!LobbyFilters(region: .europe).matches(lobby, joinedIDs: []))
        var invalid = ConnectedSquadListing(id: "squad-" + UUID().uuidString, ownerUID: lobby.host, title: lobby.title,
            goal: lobby.goal, game: lobby.game.rawValue, rank: lobby.rank.rawValue, language: lobby.language.rawValue,
            style: lobby.style.rawValue, capacity: lobby.capacity)
        invalid.region = "Unrecognised region"
        await #expect(throws: CaseServiceIssue.self) { try await ownerDirectory.create(invalid) }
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

    @Test func departureNeedsOneCurrentConfirmationForTheSameAccountAndRoom() throws {
        var state = SquadSeatState()
        let squad = "rl-doubles", room = "voice-rl-doubles"
        let start = state.begin(.refresh)
        state.finish(try #require(start), roster: .init(count: 2, joined: true))
        let bypass = state.begin(.leave)
        #expect(bypass == nil)
        for reason in ["cancel", "changed account", "changed room", "confirm"] {
            let shown = state.askToLeave(owner: "member", squad: squad, room: room)
            try #require(shown)
            let request = try #require(state.departure)
            let duplicate = state.askToLeave(owner: "member", squad: squad, room: room)
            #expect(!duplicate)
            if reason == "cancel" { state.stay() }
            let result = state.confirmLeave(request, owner: reason == "changed account" ? "other" : "member",
                                            squad: squad, room: reason == "changed room" ? "commons" : room)
            let repeated = state.confirmLeave(request, owner: "member", squad: squad, room: room)
            #expect(repeated == nil)
            if reason == "confirm" {
                #expect(result != nil && state.operation == .leave && state.leavingOwner == "member")
                state.finish(try #require(result), roster: .init(count: 2, joined: false))
                #expect(!state.permits(squad: squad, room: room))
            } else {
                #expect(result == nil && state.operation == nil && state.leavingOwner == nil)
                #expect(state.permits(squad: squad, room: room))
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func twoPrivateSavesAndConfirmedDepartureSurviveInterruptedResponses() async throws {
        // The only injected faults are a dropped PATCH before sending and a lost
        // successful roster response. All persisted data comes from real emulators.
        var dropSave = true, loseReply = false, writes = 0, commits = 0
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let guest = FirebaseIdentityService(configuration: .emulator) { request in
            guard let url = request.url, url.host == "127.0.0.1", url.scheme == "http",
                  [9099, 8080, 9000].contains(url.port ?? 0) else { throw URLError(.badURL) }
            if request.httpMethod != "GET" { writes += 1 }
            if dropSave && request.httpMethod == "PATCH" && url.path.contains("/privateHighlightReactions/") {
                dropSave = false
                throw URLError(.notConnectedToInternet)
            }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if url.path.hasSuffix(":commit") && http.statusCode == 200 {
                commits += 1
                if loseReply { loseReply = false; throw URLError(.timedOut) }
            }
            return (data, http.statusCode)
        }
        let host = FirebaseIdentityService(configuration: .emulator)
        let first = FirebaseIdentityService(configuration: .emulator)
        let second = FirebaseIdentityService(configuration: .emulator)
        for account in [host, guest, first, second] {
            _ = try await account.register(email: "seat-\(UUID().uuidString)@example.test", password: UUID().uuidString)
        }
        let hostID = try #require(host.identity?.userID)
        let guestID = try #require(guest.identity?.userID)
        let saved = FirebaseHighlightReactions(account: guest)
        let other = FirebaseHighlightReactions(account: host)
        let clip = "rl-backboard"
        var updates = HighlightUpdates()
        let change = HighlightChange(id: clip, action: .save, selected: true)
        let start = updates.begin(change)
        let attempted = try #require(start)
        await #expect(throws: IdentityIssue.unavailable) { try await saved.set(.save, to: true, clipID: clip) }
        updates.complete(attempted, success: false)
        #expect(!dropSave && updates.failed == change && updates.reactions.saved.isEmpty)
        #expect(try await saved.load().saved.isEmpty)
        let retry = updates.begin(try #require(updates.failed))
        try await saved.set(.save, to: true, clipID: clip)
        updates.complete(try #require(retry), success: true)
        #expect(updates.failed == nil && updates.reactions.saved == [clip])
        #expect(try await other.load().saved.isEmpty)
        try await other.set(.save, to: true, clipID: "val-retake")
        #expect(try await other.load().saved == ["val-retake"])
        #expect(try await saved.load().saved == [clip])

        let draft = SquadDraft(title: "Evening doubles", goal: "Practise rotations", game: .rocketLeague,
                               rank: .gold, language: .arabic, style: .casual, capacity: 2)
        let lobby = try draft.lobby(host: hostID)
        let squad = lobby.id, room = LoungeRoom.squad(lobby).id
        try await FirebaseSquadDirectory(account: host).create(.init(id: squad, ownerUID: hostID,
            title: lobby.title, goal: lobby.goal, game: lobby.game.rawValue, rank: lobby.rank.rawValue,
            language: lobby.language.rawValue, style: lobby.style.rawValue, capacity: 2))
        let seats = FirebaseSquadMembership(account: guest)
        let queued = FirebaseSquadMembership(account: first), next = FirebaseSquadMembership(account: second)
        #expect(try await seats.join(squad).joined)
        #expect(try await FirebaseSquadDirectory(account: guest).joinedIDs() == [squad])
        #expect(try await queued.wait(squad).position == 1)
        #expect(try await next.wait(squad).position == 2)
        let summaries = try await seats.summaries([squad, "rl-doubles"])
        #expect(summaries[squad]?.joined == true && summaries[squad]?.count == 2)
        #expect(summaries[squad]?.position == nil && summaries[squad]?.waitingCount == 2)
        #expect(try await queued.summaries([squad])[squad]?.position == 1)
        await #expect(throws: CaseServiceIssue.self) { try await seats.summaries([squad, squad]) }
        await #expect(throws: CaseServiceIssue.self) { try await seats.summaries(["../bad"]) }
        let guestVoice = FirebaseLoungeService(account: guest), hostVoice = FirebaseLoungeService(account: host)
        try await FirebaseSquadMembership(account: host).waitForLoungeAccess(squad)
        try await seats.waitForLoungeAccess(squad)
        try await hostVoice.setJoined(true, room: room)
        try await guestVoice.setJoined(true, room: room)
        #expect(try await hostVoice.membership(room: room).joined)
        #expect(try await guestVoice.membership(room: room).joined)
        try await guestVoice.setJoined(false, room: room)
        #expect(try await !guestVoice.membership(room: room).joined)
        #expect(try await seats.roster(squad).joined)
        try await seats.waitForLoungeAccess(squad)
        try await guestVoice.setJoined(true, room: room)

        var state = SquadSeatState()
        let read = state.begin(.refresh)
        state.finish(try #require(read), roster: try await seats.roster(squad))
        let beforeCancel = writes
        _ = state.askToLeave(owner: guestID, squad: squad, room: room)
        let cancelled = try #require(state.departure)
        state.stay()
        let stale = state.confirmLeave(cancelled, owner: guestID, squad: squad, room: room)
        #expect(stale == nil && state.operation == nil && writes == beforeCancel)
        #expect(try await guestVoice.membership(room: room).joined)
        #expect(try await seats.roster(squad) == state.roster)
        #expect(try await queued.roster(squad).position == 1)

        let beforeLeave = commits
        _ = state.askToLeave(owner: guestID, squad: squad, room: room)
        let prompt = try #require(state.departure)
        let confirmed = state.confirmLeave(prompt, owner: guestID, squad: squad, room: room)
        let token = try #require(confirmed)
        let duplicate = state.confirmLeave(prompt, owner: guestID, squad: squad, room: room)
        #expect(duplicate == nil && state.operation == .leave)
        loseReply = true
        // A lost successful response is recoverable only by confirming the exact
        // transition. Compare against a second, independent read of the saved roster.
        let recovered = try await seats.leave(squad, lounge: room)
        let persisted = try await seats.roster(squad)
        #expect(recovered == persisted)
        #expect(recovered == .init(count: 2, joined: false, waitingCount: 1))
        state.finish(token, roster: recovered)
        #expect(!loseReply && commits == beforeLeave + 1)
        #expect(state.roster == .init(count: 2, joined: false, waitingCount: 1))
        #expect(try await queued.roster(squad).joined)
        #expect(try await next.roster(squad).position == 1)
        try await queued.waitForLoungeAccess(squad)
        for _ in 0..<20 {
            if try await !guest.hasSquadLoungeGrant(squad: squad, uid: guestID) { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(try await !guest.hasSquadLoungeGrant(squad: squad, uid: guestID))
        await #expect(throws: CaseServiceIssue.invalidInput("Join this squad before opening its lounge.")) {
            try await guestVoice.setJoined(true, room: room)
        }
        #expect(try await hostVoice.membership(room: room).joined)
        try await hostVoice.setJoined(false, room: room)
    }


    @Test func lostSquadAcknowledgementNeedsAnExactNewRosterAndNeverRepeatsTheWrite() async throws {
        let previous = Data(#"{"fields":{"members":{"arrayValue":{"values":[{"stringValue":"host"}]}}},"updateTime":"2026-12-31T01:00:00Z"}"#.utf8)
        let expected = #"{"fields":{"members":{"arrayValue":{"values":[{"stringValue":"host"},{"stringValue":"member"}]}}},"updateTime":"2026-12-31T01:00:01Z"}"#
        for mode in ["timeout", "gateway", "stale", "different", "unchanged", "missing", "denied", "readDenied", "readOffline", "forbiddenConflict", "changedWaitlist", "wrongDocument"] {
            var reads = 0, writes = 0
            let client = FirebaseIdentityService { request in
                if request.url?.path.hasSuffix("accounts:signInWithPassword") == true {
                    return (Data(#"{"localId":"member","idToken":"fake"}"#.utf8), 200)
                }
                if request.httpMethod == "GET" {
                    reads += 1
                    if reads == 1 || mode == "unchanged" { return (previous, 200) }
                    if mode == "readDenied" { return (Data(), 403) }
                    if mode == "readOffline" { throw URLError(.timedOut) }
                    if mode == "missing" { return (Data(), 404) }
                    var reply = expected
                    if mode == "changedWaitlist" {
                        reply = reply.replacingOccurrences(of: #""members":"#, with: #""waiting":{"arrayValue":{"values":[{"stringValue":"other"}]}},"members":"#)
                    }
                    if mode == "wrongDocument" {
                        reply = reply.replacingOccurrences(of: #""fields":"#, with: #""name":"projects/demo-nexus/databases/(default)/documents/squadRosters/wrong","fields":"#)
                    }
                    if mode == "stale" { reply = reply.replacingOccurrences(of:"01:00:01",with:"01:00:00") }
                    if mode == "different" { reply = reply.replacingOccurrences(of:"\"member\"",with:"\"rival\"") }
                    return (Data(reply.utf8), 200)
                }
                writes += 1
                if mode == "denied" { return (Data(), 403) }
                if mode == "forbiddenConflict" { return (Data(#"{"error":{"status":"ABORTED"}}"#.utf8), 403) }
                if mode == "gateway" { return (Data(), 503) }
                throw URLError(.timedOut)
            }
            _ = try await client.signIn(email: "member@example.test", password: "unused-pw")
            let squad = FirebaseSquadMembership(account:client)
            if mode == "timeout" || mode == "gateway" {
                let result = try await squad.join("rl-doubles")
                #expect(result == .init(count:2,joined:true))
            } else if mode == "wrongDocument" {
                await #expect(throws: CaseServiceIssue.invalidResponse) { try await squad.join("rl-doubles") }
            } else if mode == "denied" || mode == "readDenied" || mode == "forbiddenConflict" {
                await #expect(throws: CaseServiceIssue.denied) { try await squad.join("rl-doubles") }
            } else {
                await #expect(throws: IdentityIssue.unavailable) { try await squad.join("rl-doubles") }
            }
            #expect(writes == 1)
            #expect(reads == 2)
        }
    }

    @Test func sameAccountReauthenticationInvalidatesAReadFromThePreviousSession() async throws {
        var switchSession: (() async throws -> Void)?
        var reads = 0
        let client = FirebaseIdentityService { request in
            if request.url?.path.hasSuffix("accounts:signInWithPassword") == true {
                return (Data(#"{"localId":"member","idToken":"test"}"#.utf8), 200)
            }
            reads += 1
            if reads == 1 { try await switchSession?() }
            return (Data(), 404)
        }
        _ = try await client.signIn(email: "member@example.test", password: "unused-pw")
        switchSession = { [weak client] in
            client?.signOut()
            _ = try await client?.signIn(email: "member@example.test", password: "unused-pw")
        }
        let service = FirebaseSquadMembership(account: client)
        // The identity layer cancels the stale read. Asking for another sign-in
        // here would incorrectly invalidate the new, already authenticated session.
        await #expect(throws: CancellationError.self) { try await service.roster("rl-doubles") }
        #expect(client.identity?.userID == "member")
        #expect(try await service.roster("rl-doubles").count == 0)
        #expect(reads == 2)
    }

    @Test func lostSquadWriteCannotContinueAfterSignOut() async throws {
        var reads = 0, writes = 0
        var disconnect: (() -> Void)?
        let client = FirebaseIdentityService { request in
            if request.url?.path.hasSuffix("accounts:signInWithPassword") == true {
                return (Data(#"{"localId":"member","idToken":"fake"}"#.utf8), 200)
            }
            if request.httpMethod == "GET" { reads += 1; return (Data(),404) }
            writes += 1
            disconnect?()
            throw URLError(.networkConnectionLost)
        }
        _ = try await client.signIn(email:"member@example.test",password:"unused-pw")
        disconnect = { [weak client] in client?.signOut() }
        do {
            _ = try await FirebaseSquadMembership(account:client).join("rl-doubles")
            Issue.record("A disconnected caller must not receive an acknowledgment.")
        } catch is CancellationError { } catch IdentityIssue.signInAgain { }
        #expect(reads == 1 && writes == 1 && client.identity == nil)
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
