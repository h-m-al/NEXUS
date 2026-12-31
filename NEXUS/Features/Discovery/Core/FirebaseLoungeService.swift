import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

nonisolated struct LoungeSuspension: LocalizedError {
    let endsAt: Date

    var errorDescription: String? {
        let end = DateFormatter.localizedString(from: endsAt, dateStyle: .medium, timeStyle: .medium)
        return "You’re suspended from lounges. You can join again after \(end)."
    }
}

/// Explicit RTDB membership survives sign-out until the member leaves. It does not transmit audio.
@MainActor
struct FirebaseLoungeService {
    struct Membership: Equatable { let count: Int; let joined: Bool }
    let account: FirebaseIdentityService

    func membership(room: String) async throws -> Membership {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        if let squad = FirebaseSquadCatalog.squad(forRoom: room) {
            try await FirebaseSquadMembership(account: account).waitForLoungeAccess(squad)
        }
        let request = URLRequest(url: try endpoint(room: room, uid: nil))
        let (data, status) = try await account.authorizedPresence(request)
        try check(status)
        do {
            let members = try JSONDecoder().decode([String: Bool]?.self, from: data) ?? [:]
            return Membership(count: members.values.filter { $0 }.count, joined: members[uid] == true)
        } catch { throw CaseServiceIssue.invalidResponse }
    }

    // A local pointer is only a reminder to check the previous room. It never grants access.
    // Scope it to the signed-in user and to a single backend, including after a relaunch.
    private func roomKey(_ uid: String) -> String {
        "nexus.lastVoiceRoom." + account.configuration.projectID + "." + uid
    }

    // A dropped PUT response does not tell us whether the seat was written.
    // Do not clear an unresolved attempt on an initial, possibly older empty snapshot.
    private func pendingKey(_ uid: String) -> String { "nexus.pendingVoiceJoin." + account.configuration.projectID + "." + uid }

    private func pendingRoom(_ uid: String) -> String? {
        UserDefaults.standard.dictionary(forKey: pendingKey(uid))?["room"] as? String
    }

    func rememberedRoom() -> String? {
        guard let uid = account.identity?.userID else { return nil }
        return UserDefaults.standard.string(forKey: roomKey(uid)) ?? pendingRoom(uid)
    }

    func observeSeat(_ joined: Bool, room: String, owner: String) {
        guard account.identity?.userID == owner else { return }
        let key = roomKey(owner)
        let confirmed = UserDefaults.standard.string(forKey: key)
        if joined {
            guard confirmed == nil || confirmed == room else { return }
            UserDefaults.standard.set(room, forKey: key)
            if pendingRoom(owner) == room { UserDefaults.standard.removeObject(forKey: pendingKey(owner)) }
        } else if confirmed == room {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    func setJoined(_ joined: Bool, room: String) async throws {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        if joined, let squad = FirebaseSquadCatalog.squad(forRoom: room) {
            try await FirebaseSquadMembership(account: account).waitForLoungeAccess(squad)
        }
        var request = URLRequest(url: try endpoint(room: room, uid: uid))
        request.httpMethod = joined ? "PUT" : "DELETE"
        if joined {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data("true".utf8)
        }
        try Task.checkCancellation()
        guard account.identity?.userID == uid else { throw IdentityIssue.signInAgain }
        let pending = pendingKey(uid)
        let attempt = UUID().uuidString
        if joined {
            if let previous = pendingRoom(uid) {
                guard previous == room else {
                    throw CaseServiceIssue.invalidInput("Leave your previous lounge before joining another.")
                }
            } else {
                UserDefaults.standard.set(["room": room, "attempt": attempt], forKey: pending)
            }
        }
        let (_, status) = try await account.authorizedPresence(request)
        if joined, [400, 401, 403].contains(status),
           UserDefaults.standard.dictionary(forKey: pending)?["attempt"] as? String == attempt {
            UserDefaults.standard.removeObject(forKey: pending)
        }
        if joined, status == 401 || status == 403,
           let end = try await account.activeLoungeSuspensionEnd(for: uid) {
            throw LoungeSuspension(endsAt: end)
        }
        try check(status)
        guard account.identity?.userID == uid else { throw IdentityIssue.signInAgain }
        if !joined, let squad = FirebaseSquadCatalog.squad(forRoom: room) {
            account.endLease(squad)
        }
        observeSeat(joined, room: room, owner: uid)
        if !joined, pendingRoom(uid) == room { UserDefaults.standard.removeObject(forKey: pending) }
    }

    func endpoint(room: String, uid: String?) throws -> URL {
        try Self.validateRoom(room)
        let base = account.configuration.databaseOrigin
        let path = FirebaseSquadCatalog.squad(forRoom: room) == nil ? "loungePresence/" + room : "squadLounges/" + room + "/presence"
        if let uid {
            guard FirebaseIdentityService.validUID(uid), uid.rangeOfCharacter(from: CharacterSet(charactersIn: ".$#[]")) == nil else {
                throw CaseServiceIssue.invalidInput("This account identifier cannot be used for room membership.")
            }
            return base.appendingPathComponent(path).appendingPathComponent(uid + ".json")
        }
        return base.appendingPathComponent(path + ".json")
    }

    private static func validateRoom(_ room: String) throws {
        guard room.range(of: #"^[A-Za-z0-9_-]{1,80}$"#, options: .regularExpression) != nil,
              !room.contains(where: { $0.isNewline }) else { throw CaseServiceIssue.invalidInput("Use 1–80 letters, numbers, hyphens or underscores for the room ID.") }
    }

    private func check(_ status: Int) throws {
        if status == 401 || status == 403 { throw CaseServiceIssue.denied }
        if !(200..<300).contains(status) { throw CaseServiceIssue.unavailable }
    }
}

extension FirebaseLoungeService {
    /// Keep the end-user credential on the native side of the voice bridge.
    func voiceSignal(room: String, peer: String, writing: [String: Any]? = nil) async throws -> Any {
        guard let uid = account.identity?.userID, uid != peer,
              FirebaseIdentityService.validLoungeUID(uid), FirebaseIdentityService.validLoungeUID(peer) else {
            throw IdentityIssue.signInAgain
        }
        try Self.validateRoom(room)
        // This path remains active when the call is minimized on a different tab.
        if let squad = FirebaseSquadCatalog.squad(forRoom: room) {
            _ = try await account.maintainLease(squad)
        }
        let url = account.configuration.databaseOrigin.appendingPathComponent("loungeVoice")
            .appendingPathComponent(room).appendingPathComponent(writing == nil ? peer : uid)
            .appendingPathComponent((writing == nil ? uid : peer) + ".json")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        if var packet = writing {
            packet["stamp"] = [".sv": "timestamp"]
            request.httpMethod = "PUT"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: packet)
        }
        let (data, status) = try await account.authorizedVoiceSignal(request)
        if status == 401 || status == 403 { throw CaseServiceIssue.denied }
        guard status == 200 else { throw CaseServiceIssue.unavailable }
        return try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
    }
}
