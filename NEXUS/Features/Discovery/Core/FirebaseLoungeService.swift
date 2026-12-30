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
        let (_, status) = try await account.authorizedPresence(request)
        if joined, status == 401 || status == 403,
           let end = try await account.activeLoungeSuspensionEnd(for: uid) {
            throw LoungeSuspension(endsAt: end)
        }
        try check(status)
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
