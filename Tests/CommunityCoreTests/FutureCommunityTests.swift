import Foundation
import Testing
@testable import NexusCommunityCore

@MainActor
struct FutureCommunityTests {
    private func inDirectory(_ body: (URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NEXUS-future-squads-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(url)
    }

    private func model(_ persona: String, in directory: URL) -> CommunityViewModel {
        CommunityViewModel(personaID: persona, repository: LocalCommunityRepository(personaID: persona, directory: directory))
    }

    @Test func lastSeatIsSharedAndUpdatesAfterLeave() throws {
        try inDirectory { dir in
            let player = model("player", in: dir)
            let coach = model("coach", in: dir)
            try player.setJoined(true, lobbyID: "rl-rotations")
            #expect(throws: CommunityError.lobbyFull) { try coach.setJoined(true, lobbyID: "rl-rotations") }
            #expect(coach.snapshot.joinedIDs.isEmpty)
            try player.setJoined(false, lobbyID: "rl-rotations")
            try coach.setJoined(true, lobbyID: "rl-rotations")
            player.refresh()
            #expect(player.directory.members(of: "rl-rotations") == ["coach"])
            #expect(model("player", in: dir).snapshot.joinedIDs.isEmpty)
        }
    }

    @Test func creatingSquadReservesHostSeatAndSurvivesRelaunch() throws {
        try inDirectory { dir in
            let player = model("player", in: dir)
            let coach = model("coach", in: dir)
            #expect(throws: CommunityError.invalidLobby) { try player.createSquad(SquadDraft()) }
            let draft = SquadDraft(title: "  Night crew  ", goal: "Practice rotations", game: .apex,
                                   rank: .silver, language: .french, style: .casual, capacity: 2)
            let lobby = try player.createSquad(draft)
            #expect(lobby.title == "Night crew")
            #expect(player.directory.members(of: lobby.id) == ["player"])
            try coach.setJoined(true, lobbyID: lobby.id)
            let reopened = model("coach", in: dir)
            #expect(reopened.occupiedSeats(in: lobby) == 2)
            reopened.filters.style = .competitive
            #expect(!reopened.visibleLobbies.contains { $0.id == lobby.id })
            reopened.filters = LobbyFilters(search: "night", style: .casual)
            #expect(reopened.visibleLobbies.map(\.id) == [lobby.id])
        }
    }

    @Test func legacyAdoptionPreservesProfilesAndConflictingLastSeatsWithoutRewritingOriginals() throws {
        try inDirectory { dir in
            var files = [URL: Data]()
            for role in ["player", "coach"] {
                var old = CommunitySnapshot(personaID: role)
                old.profile.username = role == "player" ? "LegacyPilot" : "LegacyCoach"
                old.joinedIDs = ["rl-rotations"]
                let id = role.utf8.map { String(format: "%02x", $0) }.joined()
                let url = dir.appendingPathComponent("community-\(id).json")
                let data = try JSONEncoder().encode(old)
                try data.write(to: url)
                files[url] = data
            }
            let player = model("player", in: dir)
            let coach = model("coach", in: dir)
            #expect(player.profile.username == "LegacyPilot")
            #expect(coach.profile.username == "LegacyCoach")
            #expect(player.directory.members(of: "rl-rotations") == ["player", "coach"])
            try player.setJoined(false, lobbyID: "rl-rotations")
            #expect(throws: CommunityError.lobbyFull) { try player.setJoined(true, lobbyID: "rl-rotations") }
            #expect(try coach.readDirectory().legacyOverflow["rl-rotations"] == nil)
            #expect(model("coach", in: dir).snapshot.joinedIDs == ["rl-rotations"])
            for (url, data) in files { #expect(try Data(contentsOf: url) == data) }
        }
    }

    @Test func malformedLegacyDataBlocksMigrationAndPreservesEvidence() throws {
        try inDirectory { dir in
            let url = dir.appendingPathComponent("community-636f616368.json")
            let invalid = Data("invalid".utf8)
            try invalid.write(to: url)
            let repo = LocalCommunityRepository(personaID: "player", directory: dir)
            #expect(throws: CommunityError.invalidArchive) { try repo.save(CommunitySnapshot(personaID: "player")) }
            #expect(try Data(contentsOf: url) == invalid)
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("squads-v2.json").path))
        }
    }

    @Test func privacyExcludesOtherPersonaAndOptOutRemovesMatchReasons() throws {
        try inDirectory { dir in
            let player = CommunityViewModel(personaID: "player",
                repository: LocalCommunityRepository(personaID: "player", directory: dir), loadImmediately: false)
            #expect(!player.hasLoaded)
            #expect(player.teammates(using: player.preferences, discoverable: { _ in true }).isEmpty)
            #expect(player.availableRooms(using: player.preferences).isEmpty)
            #expect(player.visibleLobbies.isEmpty)
            player.refresh()
            #expect(player.hasLoaded)
            #expect(player.teammates(using: player.preferences, discoverable: { _ in false }).isEmpty)
            let visible = player.teammates(using: .init(enabled: false), discoverable: { _ in true })
            #expect(visible.map(\.id) == ["coach"])
            #expect(visible.first?.score == 0 && visible.first?.reasons == [])
            #expect(player.rankedLobbies(using: .init(enabled: false)).allSatisfy { $0.score == 0 })
        }
    }

    @Test func simultaneousProfileEditsMergeUnrelatedFieldsAndDetectConflicts() throws {
        try inDirectory { dir in
            let first = model("player", in: dir)
            let second = model("player", in: dir)
            let base = first.profile
            var earlier = base
            earlier.username = "NewPilot"
            try first.saveProfile(earlier, editing: base)
            var later = base
            later.rank = .diamond
            try second.saveProfile(later, editing: base)
            #expect(second.profile.username == "NewPilot")
            #expect(second.profile.rank == .diamond)

            later.username = "DifferentPilot"
            #expect(throws: CommunityError.profileChanged) { try second.saveProfile(later, editing: base) }
            #expect(model("player", in: dir).profile.username == "NewPilot")
            #expect(second.profile.rank == .diamond)
        }
    }

    @Test func oversizedPhotoCannotReplaceExistingProfile() throws {
        try inDirectory { dir in
            let player = model("player", in: dir)
            var updated = player.profile
            updated.avatarJPEG = Data(repeating: 0, count: 100_000)
            #expect(throws: CommunityError.invalidPhoto) { try player.saveProfile(updated) }
            #expect(model("player", in: dir).profile.avatarJPEG == nil)
        }
    }
}

@MainActor
struct FutureLoungeTests {
    private func room(capacity: Int = 2, access: LoungeAccess = .open, invited: Set<String> = []) throws -> LoungeRoom {
        try LoungeRoom.make(title: "Review room", game: .valorant, language: .arabic, capacity: capacity,
                            owner: "player", access: access, invited: invited)
    }

    @Test func privateRoomsCheckAccessOnDiscoveryAndDirectJoin() throws {
        var state = LocalSquadDirectory()
        let privateRoom = try room(access: .invited)
        let invitedRoom = try room(access: .invited, invited: ["coach"])
        state.voiceRooms = [privateRoom, invitedRoom]
        let service = LocalLoungeService()
        #expect(!privateRoom.permits(persona: "coach", state: state))
        #expect(throws: LoungeError.membershipRequired) {
            try service.connect(persona: "coach", to: privateRoom.id, muted: true, state: state)
        }
        #expect(throws: LoungeError.membershipRequired) {
            try service.connect(persona: "admin", to: invitedRoom.id, muted: true, state: state)
        }
        let seat = try service.connect(persona: "coach", to: invitedRoom.id, muted: false, state: state)
        #expect(service.attendees(for: seat).map(\.persona) == ["coach"])
        let unauthorized = LoungeSeat(id: UUID(), persona: "player", roomID: invitedRoom.id, muted: true)
        #expect(service.attendees(for: unauthorized).isEmpty)
    }

    @Test func fullRoomAndStaleSeatNeverDisplaceAConnectedPersona() throws {
        let small = try room(capacity: 1)
        var state = LocalSquadDirectory()
        state.voiceRooms = [small]
        let service = LocalLoungeService()
        let first = try service.connect(persona: "player", to: small.id, muted: true, state: state)
        #expect(throws: LoungeError.roomFull) {
            try service.connect(persona: "coach", to: small.id, muted: true, state: state)
        }
        #expect(throws: LoungeError.alreadyConnected) {
            try service.connect(persona: "player", to: "commons", muted: true, state: state)
        }
        service.leave(first)
        let replacement = try service.connect(persona: "player", to: small.id, muted: true, state: state)
        service.leave(first)
        service.update(first)
        #expect(service.attendees(for: first).isEmpty)
        #expect(service.attendees(for: replacement).map(\.persona) == ["player"])
    }

    @Test func reconnectChecksCurrentSquadMembershipAndDoesNotLeaveGhostSeats() throws {
        var state = LocalSquadDirectory()
        var player = state.snapshot(for: "player")
        player.joinedIDs = ["rl-rotations"]
        state.personas["player"] = player
        let roomID = "voice-rl-rotations"
        let service = LocalLoungeService()
        let session = LoungeSession(persona: "player", roomID: roomID, service: service) { state }
        try session.join(muted: false)
        session.setAudio(muted: false, deafened: true)
        #expect(session.participants.first?.muted == true)
        #expect(session.seat?.deafened == true)
        session.interrupt()
        #expect(session.participants.isEmpty && session.phase == .interrupted)
        player.joinedIDs = []
        state.personas["player"] = player
        #expect(throws: LoungeError.membershipRequired) { try session.join(muted: true) }
        #expect(session.seat == nil)
        player.joinedIDs = ["rl-rotations"]
        state.personas["player"] = player
        try session.join(muted: true)
        session.leave()
        #expect(session.phase == .idle && session.participants.isEmpty)
    }

    @Test func customRoomSurvivesRelaunchAndOtherPersonaCannotForgeOwnership() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = LocalCommunityRepository(personaID: "player", directory: dir)
        let other = LocalCommunityRepository(personaID: "coach", directory: dir)
        let privateRoom = try room(access: .invited)
        #expect(throws: LoungeError.invalidRoom) { try other.createRoom(privateRoom) }
        try repo.createRoom(privateRoom)
        #expect(try other.directoryState().voiceRooms == [privateRoom])
        #expect(throws: CommunityError.invalidArchive) { try repo.createRoom(privateRoom) }
        #expect(try repo.directoryState().voiceRooms == [privateRoom])
    }
}
