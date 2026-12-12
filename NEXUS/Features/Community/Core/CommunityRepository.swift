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

    var lobbies: [GameLobby] { GameLobby.samples + customSquads }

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
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                           appropriateFor: nil, create: false)
            .appendingPathComponent("NEXUS-Sprint1-Demo", isDirectory: true)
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
        }
        state.personas[personaID] = snapshot
        for id in original.joinedIDs.subtracting(snapshot.joinedIDs) {
            state.legacyOverflow[id]?.remove(personaID)
            if let lobby = state.lobbies.first(where: { $0.id == id }),
               state.members(of: id).count + lobby.occupants <= lobby.capacity { state.legacyOverflow[id] = nil }
        }
        try persist(state)
    }

    func create(_ draft: SquadDraft) throws -> GameLobby {
        var state = try directoryState()
        var snapshot = state.snapshot(for: personaID)
        let lobby = try draft.lobby(host: snapshot.profile.username)
        state.customSquads.append(lobby)
        snapshot.joinedIDs.insert(lobby.id)
        state.personas[personaID] = snapshot
        try persist(state)
        return lobby
    }

    func createRoom(_ room: LoungeRoom) throws {
        var state = try directoryState()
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
