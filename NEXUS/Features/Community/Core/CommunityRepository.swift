import Foundation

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

@MainActor
final class LocalCommunityRepository: CommunityRepository {
    private let personaID: String
    private let directory: URL?

    init(personaID: String, directory: URL? = nil) {
        self.personaID = personaID
        self.directory = directory
    }

    private func archiveURL() throws -> URL {
        let directory = try directory ?? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appendingPathComponent("NEXUS-Sprint1-Demo", isDirectory: true)
        // Encode the identifier as a single path segment even when a future service supplies it.
        let fileID = personaID.utf8.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("community-\(fileID).json")
    }

    func load() throws -> CommunitySnapshot {
        let url = try archiveURL()
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return CommunitySnapshot(personaID: personaID)
        }
        guard let archive = try? JSONDecoder().decode(CommunitySnapshot.self, from: data) else {
            throw CommunityError.invalidArchive
        }
        try validate(archive)
        return archive
    }

    func save(_ snapshot: CommunitySnapshot) throws {
        // Reject invalid data before creating directories or replacing the last good archive.
        try validate(snapshot)
        let url = try archiveURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(snapshot)
        try data.write(to: url, options: .atomic)
    }

    private func validate(_ snapshot: CommunitySnapshot) throws {
        guard snapshot.version == 1,
              (try? snapshot.profile.validated()) == snapshot.profile,
              snapshot.joinedIDs.allSatisfy({ id in
                  GameLobby.samples.contains { $0.id == id && $0.occupants < $0.capacity }
              }) else {
            throw CommunityError.invalidArchive
        }
    }
}
