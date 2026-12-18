import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
struct FirebaseSquadMembership {
    struct Roster: Equatable {
        let count: Int
        let joined: Bool
        var waitingCount = 0
        var position: Int?
    }

    private struct Seats: Equatable {
        var members: [String]
        var waiting: [String]
        let version: String?

        func view(for uid: String) -> Roster {
            Roster(count: members.count, joined: members.contains(uid), waitingCount: waiting.count,
                   position: waiting.firstIndex(of: uid).map { $0 + 1 })
        }
    }

    // The same six IDs and capacities are enforced by the squadRosters rules.
    private static let capacities = ["rl-rotations": 3, "val-retakes": 5, "ow-dive": 5,
                                     "apex-route": 3, "rl-doubles": 2, "val-scrim": 5]
    let account: FirebaseIdentityService

    static func squad(forRoom room: String) -> String? {
        guard room.hasPrefix("voice-") else { return nil }
        let id = String(room.dropFirst("voice-".count))
        return capacities[id] == nil ? nil : id
    }

    func waitForLoungeAccess(_ squad: String) async throws {
        guard try await roster(squad).joined else {
            throw CaseServiceIssue.invalidInput("Join this squad before opening its lounge.")
        }
        try await waitForGrant(squad, granted: true)
    }

    private func waitForGrant(_ squad: String, granted: Bool) async throws {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        for attempt in 0..<17 {
            if try await account.hasSquadLoungeGrant(squad: squad, uid: uid) == granted { return }
            if attempt < 16 { try await Task.sleep(for: .milliseconds(250)) }
        }
        throw CaseServiceIssue.invalidInput(granted
            ? "Your seat is saved. Lounge access is still syncing. Try opening the lounge again."
            : "Your seat was released. Lounge access is still syncing. Refresh and try again.")
    }

    func roster(_ squad: String) async throws -> Roster {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        return try await read(squad).view(for: uid)
    }

    func join(_ squad: String) async throws -> Roster {
        try await change(squad) { state, uid, capacity in
            if state.members.contains(uid) { return }
            guard state.members.count < capacity, state.waiting.isEmpty else {
                throw CaseServiceIssue.invalidInput("The squad is full. Join its waitlist for the next seat.")
            }
            state.members.append(uid)
        }
    }

    func wait(_ squad: String) async throws -> Roster {
        try await change(squad) { state, uid, capacity in
            if state.waiting.contains(uid) || state.members.contains(uid) { return }
            guard state.members.count == capacity else {
                throw CaseServiceIssue.invalidInput("A seat is open. Refresh the squad and join it.")
            }
            state.waiting.append(uid)
        }
    }

    func withdraw(_ squad: String) async throws -> Roster {
        try await change(squad) { state, uid, _ in state.waiting.removeAll { $0 == uid } }
    }

    func leave(_ squad: String, lounge: String) async throws -> Roster {
        guard Self.capacities[squad] != nil, lounge == "voice-" + squad else {
            throw CaseServiceIssue.invalidInput("Choose a catalog squad.")
        }
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        // Retain the seat if the lounge cleanup fails, so the player can retry.
        try await FirebaseLoungeService(account: account).setJoined(false, room: lounge)
        guard account.identity?.userID == uid else { throw IdentityIssue.signInAgain }
        let result = try await change(squad) { state, uid, _ in
            guard let i = state.members.firstIndex(of: uid) else { return }
            state.members.remove(at: i)
            if !state.waiting.isEmpty { state.members.append(state.waiting.removeFirst()) }
        }
        try await waitForGrant(squad, granted: false)
        return result
    }

    private func change(_ squad: String, edit: (inout Seats, String, Int) throws -> Void) async throws -> Roster {
        guard let capacity = Self.capacities[squad] else { throw CaseServiceIssue.invalidInput("Choose a catalog squad.") }
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        for _ in 0..<8 {
            let before = try await read(squad)
            guard account.identity?.userID == uid else { throw IdentityIssue.signInAgain }
            var next = before
            try edit(&next, uid, capacity)
            if next == before { return next.view(for: uid) }
            do {
                if try await save(next, squad: squad) { return next.view(for: uid) }
            } catch CaseServiceIssue.denied {
                // On a stale write, rules can reject the transition before checking updateTime.
                guard try await read(squad).version != before.version else { throw CaseServiceIssue.denied }
            }
        }
        throw CaseServiceIssue.invalidInput("The squad changed again. Refresh and try once more.")
    }

    private func read(_ squad: String) async throws -> Seats {
        guard Self.capacities[squad] != nil else { throw CaseServiceIssue.invalidInput("Choose a catalog squad.") }
        let url = account.configuration.firestoreURL.appendingPathComponent("squadRosters").appendingPathComponent(squad)
        let (data, status) = try await account.authorized(URLRequest(url: url))
        if status == 404 { return Seats(members: [], waiting: [], version: nil) }
        try check(status)
        struct Strings: Decodable {
            struct Elements: Decodable {
                struct Element: Decodable { let stringValue: String }
                let values: [Element]?
            }
            let arrayValue: Elements
            var values: [String] { (arrayValue.values ?? []).map(\.stringValue) }
        }
        struct Document: Decodable {
            struct Fields: Decodable { let members: Strings; let waiting: Strings? }
            let fields: Fields
            let updateTime: String
        }
        guard let doc = try? JSONDecoder().decode(Document.self, from: data) else { throw CaseServiceIssue.invalidResponse }
        return Seats(members: doc.fields.members.values, waiting: doc.fields.waiting?.values ?? [], version: doc.updateTime)
    }

    private func save(_ state: Seats, squad: String) async throws -> Bool {
        func strings(_ values: [String]) -> [String: Any] {
            ["arrayValue": ["values": values.map { ["stringValue": $0] }]]
        }
        let config = account.configuration
        let name = config.databaseName + "/documents/squadRosters/" + squad
        let condition: [String: Any] = state.version.map { ["updateTime": $0] } ?? ["exists": false]
        let write: [String: Any] = ["update": ["name": name, "fields": ["members": strings(state.members), "waiting": strings(state.waiting)]],
                                    "currentDocument": condition]
        let url = URL(string: config.firestoreURL.absoluteString + ":commit")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["writes": [write]])
        let (body, status) = try await account.authorized(request)
        if status != 200 {
            struct Response: Decodable { struct Detail: Decodable { let status: String }; let error: Detail }
            let code = (try? JSONDecoder().decode(Response.self, from: body))?.error.status
            if ["ABORTED", "ALREADY_EXISTS", "FAILED_PRECONDITION"].contains(code) { return false }
            try check(status)
        }
        return true
    }

    private func check(_ status: Int) throws {
        if status == 401 || status == 403 { throw CaseServiceIssue.denied }
        guard status == 200 else { throw CaseServiceIssue.unavailable }
    }
}
