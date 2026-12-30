import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif

nonisolated struct CommunitySnapshot: Codable, Equatable {
    let version: Int
    var profile: GamerProfile
    var joinedIDs: Set<String>

    init(personaID: String) {
        version = 1
        profile = .sample(for: personaID)
        joinedIDs = []
    }
}

@MainActor
protocol CommunityRepository {
    func load() throws -> CommunitySnapshot
    func save(_ snapshot: CommunitySnapshot) throws
}

nonisolated struct LocalSquadDirectory: Codable {
    static let personas = ["player", "coach", "admin"]
    var version = 2
    var personas: [String: CommunitySnapshot] = [:]
    var customSquads: [GameLobby] = []
    var voiceRooms: [LoungeRoom] = []
    // v1 allowed different personas to occupy the same final seat independently.
    // Preserve those entries, close the squad to new joins, and retire exceptions on leave.
    var legacyOverflow: [String: Set<String>] = [:]
    var waitlists: [String: [SquadWaitlistEntry]] = [:]
    var nextWaitlistSequence = 0

    init() {}

    enum CodingKeys: String, CodingKey {
        case version, personas, customSquads, voiceRooms, legacyOverflow, waitlists, nextWaitlistSequence
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        personas = try container.decode([String: CommunitySnapshot].self, forKey: .personas)
        customSquads = try container.decode([GameLobby].self, forKey: .customSquads)
        voiceRooms = try container.decode([LoungeRoom].self, forKey: .voiceRooms)
        legacyOverflow = try container.decode([String: Set<String>].self, forKey: .legacyOverflow)
        waitlists = try container.decodeIfPresent([String: [SquadWaitlistEntry]].self, forKey: .waitlists) ?? [:]
        nextWaitlistSequence = try container.decodeIfPresent(Int.self, forKey: .nextWaitlistSequence) ?? 0
    }

    var lobbies: [GameLobby] { GameLobby.samples + customSquads }

    func waitlist(for id: String) -> [SquadWaitlistEntry] {
        SquadWaitlistEntry.ordered(waitlists[id] ?? [])
    }

    func waitlistPosition(of personaID: String, in lobbyID: String) -> Int? {
        waitlist(for: lobbyID).firstIndex(where: { $0.personaID == personaID }).map { $0 + 1 }
    }

    func members(of id: String) -> Set<String> {
        Set(personas.compactMap { $0.value.joinedIDs.contains(id) ? $0.key : nil })
    }

    func snapshot(for id: String) -> CommunitySnapshot {
        personas[id] ?? CommunitySnapshot(personaID: id)
    }

    func validate() throws {
        let all = lobbies
        let ids = Set(all.map(\.id))
        guard version == 2, ids.count == all.count,
              Set(personas.keys).isSubset(of: Set(Self.personas)),
              customSquads.allSatisfy({ squad in
                  squad.id.hasPrefix("squad-") && squad.occupants == 0 && (2...16).contains(squad.capacity)
                  && (3...50).contains(squad.title.count) && (5...200).contains(squad.goal.count)
                  && (3...20).contains(squad.host.count)
              }),
              personas.values.allSatisfy({ value in
                  value.version == 1 && (try? value.profile.validated()) == value.profile
                  && value.joinedIDs.isSubset(of: ids)
              }),
              Set(voiceRooms.map(\.id)).count == voiceRooms.count,
              voiceRooms.allSatisfy({ $0.validStoredRoom }),
              legacyOverflow.allSatisfy({ record in
                  GameLobby.samples.contains { $0.id == record.key && $0.occupants < $0.capacity }
                  && record.value.isSubset(of: members(of: record.key))
              }) else { throw CommunityError.invalidArchive }
        guard nextWaitlistSequence >= 0,
              waitlists.allSatisfy({ lobbyID, entries in
                  guard ids.contains(lobbyID) else { return false }
                  let seated = members(of: lobbyID)
                  let waitingPersonas = entries.map(\.personaID)
                  return Set(waitingPersonas).count == waitingPersonas.count
                      && entries.allSatisfy { entry in
                          Self.personas.contains(entry.personaID)
                          && !seated.contains(entry.personaID)
                          && entry.sequence >= 0
                      }
              }) else { throw CommunityError.invalidArchive }
        for lobby in all {
            let joined = members(of: lobby.id)
            if lobby.occupants + joined.count > lobby.capacity,
               legacyOverflow[lobby.id] != joined { throw CommunityError.invalidArchive }
        }
    }
}

@MainActor
protocol SquadDirectoryRepository: CommunityRepository {
    func directoryState() throws -> LocalSquadDirectory
    func create(_ draft: SquadDraft) throws -> GameLobby
    func createRoom(_ room: LoungeRoom) throws
    @discardableResult
    func joinWaitlist(lobbyID: String, at date: Date) throws -> Int
    func leaveWaitlist(lobbyID: String) throws
}

@MainActor
final class LocalCommunityRepository: SquadDirectoryRepository {
    private let personaID: String
    private let directory: URL?

    init(personaID: String, directory: URL? = nil) {
        self.personaID = personaID
        self.directory = directory
    }

    private func folder() throws -> URL {
        if let directory { return directory }
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: false)
        return NexusFiles.demoRoot(base).appendingPathComponent("NEXUS-Sprint1-Demo", isDirectory: true)
    }

    private func archiveURL() throws -> URL {
        if let directory { return directory.appendingPathComponent("squads-v2.json") }
        return try NexusFiles.url("squads-v2.json")
    }

    func load() throws -> CommunitySnapshot {
        try directoryState().snapshot(for: personaID)
    }

    func directoryState() throws -> LocalSquadDirectory {
        guard LocalSquadDirectory.personas.contains(personaID) else { throw CommunityError.invalidArchive }
        let url = try archiveURL()
        do {
            let data = try Data(contentsOf: url)
            let state: LocalSquadDirectory
            do { state = try JSONDecoder().decode(LocalSquadDirectory.self, from: data) }
            catch { throw CommunityError.invalidArchive }
            try state.validate()
            return state
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return try importedLegacyState()
        }
    }

    private func importedLegacyState() throws -> LocalSquadDirectory {
        var state = LocalSquadDirectory()
        let folder = try folder()
        for id in LocalSquadDirectory.personas {
            let hex = id.utf8.map { String(format: "%02x", $0) }.joined()
            let url = folder.appendingPathComponent("community-\(hex).json")
            let data: Data
            do { data = try Data(contentsOf: url) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { continue }
            guard let record = try? JSONDecoder().decode(CommunitySnapshot.self, from: data),
                  record.joinedIDs.allSatisfy({ id in
                    GameLobby.samples.contains { $0.id == id && $0.occupants < $0.capacity }
                  }) else { throw CommunityError.invalidArchive }
            state.personas[id] = record
        }
        for lobby in GameLobby.samples {
            let members = state.members(of: lobby.id)
            if lobby.occupants + members.count > lobby.capacity { state.legacyOverflow[lobby.id] = members }
        }
        try state.validate()
        return state
    }

    func save(_ snapshot: CommunitySnapshot) throws {
        var state = try directoryState()
        let original = state.snapshot(for: personaID)
        for id in snapshot.joinedIDs.subtracting(original.joinedIDs) {
            guard let lobby = state.lobbies.first(where: { $0.id == id }) else { throw CommunityError.unknownLobby }
            guard state.members(of: id).count + lobby.occupants < lobby.capacity else { throw CommunityError.lobbyFull }
            if var entries = state.waitlists[id] {
                entries.removeAll { $0.personaID == personaID }
                state.waitlists[id] = entries.isEmpty ? nil : SquadWaitlistEntry.ordered(entries)
            }
        }
        state.personas[personaID] = snapshot
        for id in original.joinedIDs.subtracting(snapshot.joinedIDs) {
            state.legacyOverflow[id]?.remove(personaID)
            if let lobby = state.lobbies.first(where: { $0.id == id }) {
                if state.members(of: id).count + lobby.occupants <= lobby.capacity {
                    state.legacyOverflow[id] = nil
                }
                if state.members(of: id).count + lobby.occupants < lobby.capacity {
                    var ordered = state.waitlist(for: id)
                    let seated = state.members(of: id)
                    if let nextIndex = ordered.firstIndex(where: {
                        LocalSquadDirectory.personas.contains($0.personaID) && !seated.contains($0.personaID)
                    }) {
                        let promoted = ordered.remove(at: nextIndex)
                        state.waitlists[id] = ordered.isEmpty ? nil : ordered
                        var promotedSnapshot = state.snapshot(for: promoted.personaID)
                        promotedSnapshot.joinedIDs.insert(id)
                        state.personas[promoted.personaID] = promotedSnapshot
                    }
                }
            }
        }
        try persist(state)
    }

    @discardableResult
    func joinWaitlist(lobbyID: String, at date: Date) throws -> Int {
        var state = try directoryState()
        guard let lobby = state.lobbies.first(where: { $0.id == lobbyID }) else { throw CommunityError.unknownLobby }
        guard !state.snapshot(for: personaID).joinedIDs.contains(lobbyID) else { throw CommunityError.alreadyJoined }
        if let existingPosition = state.waitlistPosition(of: personaID, in: lobbyID) {
            return existingPosition
        }
        guard state.members(of: lobbyID).count + lobby.occupants >= lobby.capacity else {
            throw CommunityError.lobbyNotFull
        }
        var entries = state.waitlist(for: lobbyID)
        entries.append(SquadWaitlistEntry(personaID: personaID, requestedAt: date, sequence: state.nextWaitlistSequence))
        state.nextWaitlistSequence += 1
        let ordered = SquadWaitlistEntry.ordered(entries)
        state.waitlists[lobbyID] = ordered
        try persist(state)
        return ordered.firstIndex(where: { $0.personaID == personaID }).map { $0 + 1 } ?? ordered.count
    }

    func leaveWaitlist(lobbyID: String) throws {
        var state = try directoryState()
        guard state.lobbies.contains(where: { $0.id == lobbyID }) else { throw CommunityError.unknownLobby }
        var entries = state.waitlist(for: lobbyID)
        guard let index = entries.firstIndex(where: { $0.personaID == personaID }) else {
            throw CommunityError.notWaitlisted
        }
        entries.remove(at: index)
        state.waitlists[lobbyID] = entries.isEmpty ? nil : entries
        try persist(state)
    }

    func create(_ draft: SquadDraft) throws -> GameLobby {
        var state = try directoryState()
        var snapshot = state.snapshot(for: personaID)
        try SharingSafety.check(draft.title, draft.goal)
        let lobby = try draft.lobby(host: snapshot.profile.username)
        state.customSquads.append(lobby)
        snapshot.joinedIDs.insert(lobby.id)
        state.personas[personaID] = snapshot
        try persist(state)
        return lobby
    }

    func createRoom(_ room: LoungeRoom) throws {
        var state = try directoryState()
        try SharingSafety.check(room.title)
        guard room.owner == personaID, room.validStoredRoom else { throw LoungeError.invalidRoom }
        state.voiceRooms.append(room)
        try persist(state)
    }

    private func persist(_ state: LocalSquadDirectory) throws {
        let url = try archiveURL()
        let store = NexusJSONStore(fileURL: url, seed: { LocalSquadDirectory() }, validate: { try $0.validate() })
        try store.save(state)
    }
}
