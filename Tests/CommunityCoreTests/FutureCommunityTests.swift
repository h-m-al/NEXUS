import Foundation
import Testing
@testable import NexusCommunityCore

@MainActor
private final class FailingDirectoryRepository: SquadDirectoryRepository {
    let wrapped: LocalCommunityRepository
    var failWrites = false
    enum Failure: Error { case writeFailed }
    init(_ wrapped: LocalCommunityRepository) { self.wrapped = wrapped }
    func load() throws -> CommunitySnapshot { try wrapped.load() }
    func directoryState() throws -> LocalSquadDirectory { try wrapped.directoryState() }
    func create(_ draft: SquadDraft) throws -> GameLobby { try wrapped.create(draft) }
    func createRoom(_ room: LoungeRoom) throws { try wrapped.createRoom(room) }
    func save(_ snapshot: CommunitySnapshot) throws {
        if failWrites { throw Failure.writeFailed }
        try wrapped.save(snapshot)
    }
    func joinWaitlist(lobbyID: String, at date: Date) throws -> Int {
        if failWrites { throw Failure.writeFailed }
        return try wrapped.joinWaitlist(lobbyID: lobbyID, at: date)
    }
    func leaveWaitlist(lobbyID: String) throws {
        if failWrites { throw Failure.writeFailed }
        try wrapped.leaveWaitlist(lobbyID: lobbyID)
    }
}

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

    @Test func practiceCommonsHasOnePreviewAndReopensMutedWithoutRetainingSeats() throws {
        try inDirectory { directory in
            let service = LocalLoungeService()
            let player = model("player", in: directory)
            let coach = model("coach", in: directory)
            let admin = model("admin", in: directory)
            #expect(admin.availableRooms(using: admin.preferences).isEmpty)
            for person in [player, coach, model("player", in: directory)] {
                let previews = person.availableRooms(using: person.preferences).filter { $0.id == "commons" }
                #expect(previews.count == 1)
                let room = try #require(previews.first?.room)
                #expect(room.title == "Practice commons" && room.access == .open)
                let session = LoungeSession(persona: person.personaID, roomID: room.id,
                                            service: service, state: person.readDirectory)
                #expect(session.phase == .idle && session.seat == nil)
                try session.join(muted: false)
                let seat = try #require(session.seat)
                #expect(seat.muted && !seat.deafened)
                try session.join(muted: false)
                #expect(session.seat?.id == seat.id && session.participants.count == 1)
                session.setAudio(muted: false, deafened: true)
                #expect(session.seat?.muted == true && session.seat?.deafened == true)
                session.setAudio(muted: false, deafened: false)
                #expect(session.seat?.muted == true && session.seat?.deafened == false)
                session.leave()
                #expect(session.seat == nil && service.attendees(for: seat).isEmpty)
                try session.join(muted: false)
                #expect(session.seat?.id != seat.id && session.seat?.muted == true)
                session.interrupt()
                #expect(session.phase == .interrupted && session.participants.isEmpty)
            }
        }
    }

    @Test func bahrainDoublesSeatPersistsWhenOnlyTheLoungeIsLeft() throws {
        try inDirectory { directory in
            let id = "rl-doubles"
            let service = LocalLoungeService()
            for returning in [false, true] {
                let player = model("player", in: directory)
                player.filters = LobbyFilters(search: "Bahrain Arabic", game: .rocketLeague)
                let listing = try #require(player.visibleLobbies.first { $0.id == id })
                let room = LoungeRoom.squad(listing.lobby)
                #expect(room.id == "voice-rl-doubles" && room.squadID == id)
                #expect(player.snapshot.joinedIDs.contains(id) == returning)
                let call = LoungeSession(persona: "player", roomID: room.id,
                                         service: service, state: player.readDirectory)
                if !returning {
                    #expect(throws: LoungeError.membershipRequired) { try call.join(muted: true) }
                    try player.setJoined(true, lobbyID: id)
                }
                player.refresh()
                #expect(player.snapshot.joinedIDs.contains(id))
                try call.join(muted: false)
                #expect(call.seat?.muted == true)
                call.leave()
                player.refresh()
                #expect(call.seat == nil && call.participants.isEmpty)
                #expect(player.snapshot.joinedIDs.contains(id))
                #expect(player.directory.members(of: id) == ["player"])
                #expect(!model("coach", in: directory).snapshot.joinedIDs.contains(id))
                if returning {
                    try player.setJoined(false, lobbyID: id)
                    #expect(throws: LoungeError.membershipRequired) { try call.join(muted: true) }
                    #expect(!player.snapshot.joinedIDs.contains(id))
                }
            }
        }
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
    @Test func waitlistQueuesTwoProfilesAndPromotesExactlyOneOnLeave() throws {
        try inDirectory { dir in
            let player = model("player", in: dir)
            let coach = model("coach", in: dir)
            let admin = model("admin", in: dir)
            try player.setJoined(true, lobbyID: "rl-rotations")
            let lobby = try #require(player.directory.lobbies.first { $0.id == "rl-rotations" })
            #expect(player.occupiedSeats(in: lobby) == lobby.capacity)

            let t0 = Date(timeIntervalSince1970: 1_700_000_000)
            let coachPos = try coach.joinWaitlist(lobbyID: "rl-rotations", at: t0)
            let adminPos = try admin.joinWaitlist(lobbyID: "rl-rotations", at: t0.addingTimeInterval(5))
            #expect(coachPos == 1)
            #expect(adminPos == 2)

            try player.setJoined(false, lobbyID: "rl-rotations")

            let reopenedCoach = model("coach", in: dir)
            let reopenedAdmin = model("admin", in: dir)
            let reopenedPlayer = model("player", in: dir)
            #expect(reopenedCoach.snapshot.joinedIDs.contains("rl-rotations"))
            #expect(!reopenedAdmin.snapshot.joinedIDs.contains("rl-rotations"))
            #expect(!reopenedPlayer.snapshot.joinedIDs.contains("rl-rotations"))
            #expect(reopenedCoach.occupiedSeats(in: lobby) == lobby.capacity)
            #expect(reopenedCoach.waitlistPosition(for: "rl-rotations") == nil)
            #expect(reopenedAdmin.waitlistPosition(for: "rl-rotations") == 1)
        }
    }

    @Test func duplicateWaitlistRequestsAreIdempotentAndSeatedOrOpenSquadsReject() throws {
        try inDirectory { dir in
            let player = model("player", in: dir)
            let coach = model("coach", in: dir)
            let admin = model("admin", in: dir)
            #expect(throws: CommunityError.lobbyNotFull) {
                try coach.joinWaitlist(lobbyID: "rl-rotations")
            }

            try player.setJoined(true, lobbyID: "rl-rotations")
            #expect(throws: CommunityError.alreadyJoined) {
                try player.joinWaitlist(lobbyID: "rl-rotations")
            }

            let t0 = Date(timeIntervalSince1970: 1_700_000_100)
            #expect(try coach.joinWaitlist(lobbyID: "rl-rotations", at: t0) == 1)
            #expect(try admin.joinWaitlist(lobbyID: "rl-rotations", at: t0.addingTimeInterval(10)) == 2)
            #expect(try coach.joinWaitlist(lobbyID: "rl-rotations", at: t0.addingTimeInterval(20)) == 1)

            let reopened = model("coach", in: dir)
            #expect(reopened.waitlist(for: "rl-rotations").map(\.personaID) == ["coach", "admin"])
        }
    }

    @Test func waitlistOrderingBreaksTiesDeterministicallyAndSurvivesReopen() throws {
        try inDirectory { dir in
            let player = model("player", in: dir)
            let coach = model("coach", in: dir)
            let admin = model("admin", in: dir)
            try player.setJoined(true, lobbyID: "rl-rotations")

            let sameTimestamp = Date(timeIntervalSince1970: 1_700_000_200)
            #expect(try coach.joinWaitlist(lobbyID: "rl-rotations", at: sameTimestamp) == 1)
            #expect(try admin.joinWaitlist(lobbyID: "rl-rotations", at: sameTimestamp) == 2)

            let reopened = model("admin", in: dir)
            #expect(reopened.waitlist(for: "rl-rotations").map(\.personaID) == ["coach", "admin"])
            #expect(reopened.waitlistPosition(for: "rl-rotations") == 2)

            let equalEntries = [
                SquadWaitlistEntry(personaID: "coach", requestedAt: sameTimestamp, sequence: 0),
                SquadWaitlistEntry(personaID: "admin", requestedAt: sameTimestamp, sequence: 0)
            ]
            #expect(SquadWaitlistEntry.ordered(equalEntries).map(\.personaID) == ["admin", "coach"])
        }
    }

    @Test func leavingWaitlistPromotesNextEligibleProfile() throws {
        try inDirectory { dir in
            let player = model("player", in: dir)
            let coach = model("coach", in: dir)
            let admin = model("admin", in: dir)
            try player.setJoined(true, lobbyID: "rl-rotations")

            let t0 = Date(timeIntervalSince1970: 1_700_000_300)
            try coach.joinWaitlist(lobbyID: "rl-rotations", at: t0)
            try admin.joinWaitlist(lobbyID: "rl-rotations", at: t0.addingTimeInterval(5))
            try coach.leaveWaitlist(lobbyID: "rl-rotations")
            #expect(throws: CommunityError.notWaitlisted) {
                try coach.leaveWaitlist(lobbyID: "rl-rotations")
            }

            admin.refresh()
            #expect(admin.waitlistPosition(for: "rl-rotations") == 1)

            try player.setJoined(false, lobbyID: "rl-rotations")
            #expect(model("admin", in: dir).snapshot.joinedIDs.contains("rl-rotations"))
            #expect(!model("coach", in: dir).snapshot.joinedIDs.contains("rl-rotations"))
            #expect(model("admin", in: dir).waitlist(for: "rl-rotations").isEmpty)
        }
    }

    @Test func legacySquadsV2ArchiveWithoutWaitlistDecodesCleanly() throws {
        try inDirectory { dir in
            let legacyJSON = """
            {
              "version": 2,
              "personas": {},
              "customSquads": [],
              "voiceRooms": [],
              "legacyOverflow": {}
            }
            """
            try Data(legacyJSON.utf8).write(to: dir.appendingPathComponent("squads-v2.json"))
            let player = model("player", in: dir)
            #expect(player.hasLoaded)
            #expect(player.loadError == nil)
            #expect(player.waitlist(for: "rl-rotations").isEmpty)
        }
    }

    @Test func failedWaitlistSavePreservesOrderAndMembership() throws {
        try inDirectory { dir in
            let player = model("player", in: dir)
            let coach = model("coach", in: dir)
            let failingRepo = FailingDirectoryRepository(LocalCommunityRepository(personaID: "admin", directory: dir))
            let admin = CommunityViewModel(personaID: "admin", repository: failingRepo)

            try player.setJoined(true, lobbyID: "rl-rotations")
            try coach.joinWaitlist(lobbyID: "rl-rotations", at: Date(timeIntervalSince1970: 1_700_000_400))

            failingRepo.failWrites = true
            #expect(throws: FailingDirectoryRepository.Failure.writeFailed) {
                try admin.joinWaitlist(lobbyID: "rl-rotations", at: Date(timeIntervalSince1970: 1_700_000_410))
            }
            #expect(admin.waitlist(for: "rl-rotations").map(\.personaID) == ["coach"])
            #expect(model("coach", in: dir).waitlist(for: "rl-rotations").map(\.personaID) == ["coach"])
            #expect(model("player", in: dir).directory.members(of: "rl-rotations") == ["player"])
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
        #expect(session.seat?.muted == true)
        session.setAudio(muted: false, deafened: false)
        #expect(session.seat?.muted == false)
        session.setAudio(muted: false, deafened: true)
        #expect(session.seat?.muted == true && session.seat?.deafened == true)
        session.setAudio(muted: false, deafened: false)
        #expect(session.seat?.muted == true && session.seat?.deafened == false)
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

@Test func localMicHelpReflectsCaptureAndOverridesStaleInput() {
    #expect(LocalMicGuide.text().hasPrefix("Unmute"))
    #expect(LocalMicGuide.text(active: true).hasPrefix("Checking"))
    #expect(!LocalMicGuide.text(active: true).contains("Unmute"))
    #expect(LocalMicGuide.text(unavailable: true).hasPrefix("Microphone off"))
    #expect(LocalMicGuide.text(requesting: true).hasPrefix("Waiting"))
    #expect(LocalMicGuide.text(deafened: true, active: true).hasPrefix("Deafened"))
    #expect(LocalMicGuide.text(interrupted: true, deafened: true, active: true).contains("Reconnect muted"))
}
