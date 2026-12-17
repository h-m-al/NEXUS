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
        guard room.range(of: #"^[A-Za-z0-9_-]{1,80}$"#, options: .regularExpression) != nil,
              !room.contains(where: { $0.isNewline }) else { throw CaseServiceIssue.invalidInput("Use 1–80 letters, numbers, hyphens or underscores for the room ID.") }
        let root = account.configuration.databaseOrigin.appendingPathComponent("loungePresence")
        if let uid {
            guard FirebaseIdentityService.validUID(uid), uid.rangeOfCharacter(from: CharacterSet(charactersIn: ".$#[]")) == nil else {
                throw CaseServiceIssue.invalidInput("This account identifier cannot be used for room membership.")
            }
            return root.appendingPathComponent(room).appendingPathComponent(uid + ".json")
        }
        return root.appendingPathComponent(room + ".json")
    }

    private func check(_ status: Int) throws {
        if status == 401 || status == 403 { throw CaseServiceIssue.denied }
        if !(200..<300).contains(status) { throw CaseServiceIssue.unavailable }
    }
}
