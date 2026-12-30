import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Public by code. A code locates a room. Only the authenticated owner can run it.
/// The @rooms namespace is outside the set of valid public and squad room names.
nonisolated struct ManagedLounge: Codable, Equatable, Identifiable, Sendable {
    enum State: String, Codable, Sendable { case open, locked, closed }
    let id: String
    let ownerUID: String
    let title: String
    var state: State
    var revision = 1

    static func recognizes(_ code: String) -> Bool {
        code.range(of: #"^host-[a-f0-9]{16}\z"#, options: .regularExpression) != nil
    }

    static func normalize(_ code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        return recognizes(trimmed.lowercased()) ? trimmed.lowercased() : trimmed
    }

    // Only canonical, unique room identifiers belong in account-local history.
    static func recentCodes(_ input: [String]) -> [String] {
        var seen = Set<String>()
        var recent: [String] = []
        for value in input {
            let code = normalize(value)
            if recognizes(code), seen.insert(code).inserted { recent.append(code) }
            if recent.count == 8 { break }
        }
        return recent
    }

    static func validTitle(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == value && (3...48).contains(trimmed.count) && trimmed.utf16.count <= 48 &&
            trimmed.rangeOfCharacter(from: .controlCharacters) == nil
    }

    @MainActor static func draft(title: String, owner: String) throws -> Self {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        try SharingSafety.check(name)
        guard validTitle(name), FirebaseIdentityService.validLoungeUID(owner) else {
            throw CaseServiceIssue.invalidInput("Use a single line with 3–48 characters for the room name.")
        }
        let key = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return Self(id: "host-" + String(key.prefix(16)), ownerUID: owner, title: name, state: .open)
    }

    func canEnter(_ uid: String) -> Bool {
        state != .closed && (state == .open || uid == ownerUID)
    }
}

@MainActor
struct FirebaseRoomDirectory {
    let account: FirebaseIdentityService

    private func request(_ code: String, write: ManagedLounge? = nil) async throws -> ManagedLounge {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        guard ManagedLounge.recognizes(code) else { throw CaseServiceIssue.invalidInput("Check the room code.") }
        let url = account.configuration.databaseOrigin.appendingPathComponent("loungePresence/@rooms/" + code + ".json")
        var req = URLRequest(url: url)
        if let write {
            guard write.ownerUID == uid, write.id == code, ManagedLounge.validTitle(write.title) else {
                throw CaseServiceIssue.denied
            }
            req.httpMethod = "PUT"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(write)
        }
        let (data, status) = try await account.authorizedPresence(req)
        guard account.identity?.userID == uid else { throw IdentityIssue.signInAgain }
        if status == 401 || status == 403 {
            if write != nil, let end = try await account.activeLoungeSuspensionEnd(for: uid) {
                throw LoungeSuspension(endsAt: end)
            }
            throw CaseServiceIssue.denied
        }
        guard status == 200 else { throw CaseServiceIssue.unavailable }
        guard let room = try? JSONDecoder().decode(ManagedLounge.self, from: data) else {
            if data == Data("null".utf8) { throw CaseServiceIssue.invalidInput("Room not found. Check the code and try again.") }
            throw CaseServiceIssue.invalidResponse
        }
        guard room.id == code, (1...Int(Int32.max)).contains(room.revision),
              ManagedLounge.validTitle(room.title), FirebaseIdentityService.validLoungeUID(room.ownerUID),
              write == nil || room == write else { throw CaseServiceIssue.invalidResponse }
        return room
    }

    func resolve(_ code: String) async throws -> ManagedLounge {
        try await request(ManagedLounge.normalize(code))
    }

    /// Keep the same draft across retries. An uncertain response may already be committed.
    func create(_ room: ManagedLounge) async throws -> ManagedLounge {
        guard room.revision == 1, room.state == .open else { throw CaseServiceIssue.invalidInput("Create an open room first.") }
        return try await persist(room)
    }

    func setState(_ state: ManagedLounge.State, for room: ManagedLounge) async throws -> ManagedLounge {
        guard room.ownerUID == account.identity?.userID, room.state != .closed else { throw CaseServiceIssue.denied }
        guard room.revision > 0, room.revision < Int(Int32.max) else { throw CaseServiceIssue.invalidInput("Refresh the room and try again.") }
        var updated = room
        updated.state = state
        updated.revision += 1
        let saved = try await persist(updated)
        if state == .closed {
            // The terminal policy already denies joins, reads and signaling.
            // Clear the old roster even when a closing member has lost connectivity.
            let url = try FirebaseLoungeService(account: account).endpoint(room: room.id, uid: nil)
            var req = URLRequest(url: url)
            req.httpMethod = "DELETE"
            if account.identity?.userID == room.ownerUID { _ = try? await account.authorizedPresence(req) }
        }
        return saved
    }

    private func persist(_ room: ManagedLounge) async throws -> ManagedLounge {
        do { return try await request(room.id, write: room) }
        catch is CancellationError { throw CancellationError() }
        catch {
            guard account.identity?.userID == room.ownerUID, let saved = try? await resolve(room.id) else { throw error }
            if saved == room { return saved }
            if saved.ownerUID == room.ownerUID, saved.state != .closed, saved.revision >= room.revision {
                throw CaseServiceIssue.conflict
            }
            throw error
        }
    }

    func remove(_ member: String, from room: ManagedLounge) async throws {
        guard room.ownerUID == account.identity?.userID, room.state != .closed,
              ManagedLounge.recognizes(room.id), member != room.ownerUID,
              FirebaseIdentityService.validLoungeUID(member) else { throw CaseServiceIssue.denied }
        let url = try FirebaseLoungeService(account: account).endpoint(room: room.id, uid: member)
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        let (_, code) = try await account.authorizedPresence(req)
        if code == 401 || code == 403 { throw CaseServiceIssue.denied }
        guard (200..<300).contains(code) else { throw CaseServiceIssue.unavailable }
    }
}
