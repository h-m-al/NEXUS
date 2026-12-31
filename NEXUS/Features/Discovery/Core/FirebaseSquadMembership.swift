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

    let account: FirebaseIdentityService

    private func requireSession(_ revision: UUID) throws {
        try Task.checkCancellation()
        guard account.identity != nil, revision == account.sessionRevision else { throw IdentityIssue.signInAgain }
    }

    nonisolated enum LoungeAccessIssue: LocalizedError, Equatable {
        case serviceUnavailable
        var errorDescription: String? {
            "Private lounge access is unavailable. Keep your seat and try Open squad lounge again later."
        }
    }

    func waitForLoungeAccess(_ squad: String) async throws {
        let session = account.sessionRevision
        guard try await roster(squad).joined else {
            throw CaseServiceIssue.invalidInput("Join this squad before opening its lounge.")
        }
        try requireSession(session)
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        if !account.configuration.isEmulator {
            // Ask for our own renewal path even if another peer is active.
            do {
                if try await account.maintainLease(squad, joining: true) {
                    try requireSession(session)
                    return
                }
            } catch IdentityIssue.unavailable {
                try requireSession(session)
                // A transport failure is not authorization. Only a current
                // RTDB read can confirm access issued by a separate watcher.
                let active = try await account.hasSquadLoungeGrant(squad: squad, uid: uid)
                try requireSession(session)
                guard active else { throw LoungeAccessIssue.serviceUnavailable }
                return
            }
            try requireSession(session)
            // No capability marker. Preserve the trusted watcher path and
            // check its actual grant, never an optimistic Firestore seat.
            for delay in [0, 1, 1, 2] {
                if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                try requireSession(session)
                let active = try await account.hasSquadLoungeGrant(squad: squad, uid: uid)
                try requireSession(session)
                if active { return }
            }
            throw LoungeAccessIssue.serviceUnavailable
        }
        try requireSession(session)
        try await waitForGrant(squad, granted: true)
    }

    private func waitForGrant(_ squad: String, granted: Bool) async throws {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        let session = account.sessionRevision
        // After a successful departure the last grant can live up to 15 seconds.
        // A departed account cannot refresh its own grant.
        let retiring = !granted && !account.configuration.isEmulator
        if retiring { account.endLease(squad) }
        for attempt in 0..<17 {
            try requireSession(session)
            let available = try await account.hasSquadLoungeGrant(squad: squad, uid: uid)
            try requireSession(session)
            if available == granted { return }
            if attempt < 16 { try await Task.sleep(for: .milliseconds(retiring ? 1_000 : 250)) }
        }
        throw CaseServiceIssue.invalidInput(granted
            ? "Your seat is saved. Lounge access is still syncing. Try opening the lounge again."
            : "Your seat was released. Lounge access is still syncing. Refresh and try again.")
    }

    func roster(_ squad: String) async throws -> Roster {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        let session = account.sessionRevision
        let seats = try await read(squad)
        try requireSession(session)
        return seats.view(for: uid)
    }

    /// One batch for a visible directory page. Never substitute sample occupants
    /// for missing or inaccessible connected documents.
    func summaries(_ ids: [String]) async throws -> [String: Roster] {
        guard let owner = account.identity?.userID else { throw IdentityIssue.signInAgain }
        guard !ids.isEmpty, ids.count <= 20, Set(ids).count == ids.count,
              ids.allSatisfy({ FirebaseSquadCatalog.supports($0) }) else { throw CaseServiceIssue.invalidResponse }
        let session = account.sessionRevision
        let raw = try await readBatch(ids)
        try requireSession(session)
        return try raw.mapValues { seats in
            let everyone = seats.members + seats.waiting
            guard Set(everyone).count == everyone.count, seats.members.count <= 16,
                  everyone.allSatisfy({ FirebaseIdentityService.validUID($0) }) else {
                throw CaseServiceIssue.invalidResponse
            }
            return seats.view(for: owner)
        }
    }

    /// Most searches finish with one read. When the top choice is full, avoid a
    /// round trip per squad. Batch results arrive in arbitrary order, so only
    /// choose a team once every expected document is accounted for.
    func firstAvailable(in ranked: [(id: String, capacity: Int)]) async throws -> String? {
        guard let first = ranked.first else { return nil }
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        guard Set(ranked.map(\.id)).count == ranked.count,
              ranked.allSatisfy({ candidate in
                  FirebaseSquadCatalog.supports(candidate.id) && (2...16).contains(candidate.capacity) &&
                      (FirebaseSquadCatalog.capacities[candidate.id] ?? candidate.capacity) == candidate.capacity
              }) else { throw CaseServiceIssue.invalidResponse }

        let session = account.sessionRevision
        func eligible(_ seats: Seats, capacity: Int) -> Bool {
            seats.members.contains(uid) || (seats.members.count < capacity && seats.waiting.isEmpty)
        }
        try Task.checkCancellation()
        let top = try await read(first.id)
        try Task.checkCancellation()
        try requireSession(session)
        if eligible(top, capacity: first.capacity) { return first.id }
        for offset in stride(from: 1, to: ranked.count, by: 5) {
            let batch = ranked.dropFirst(offset).prefix(5)
            let results = try await readBatch(batch.map(\.id))
            try Task.checkCancellation()
            try requireSession(session)
            for candidate in batch {
                guard let seats = results[candidate.id] else { throw CaseServiceIssue.invalidResponse }
                if eligible(seats, capacity: candidate.capacity) { return candidate.id }
            }
        }
        return nil
    }

    private func readBatch(_ ids: [String]) async throws -> [String: Seats] {
        let config = account.configuration
        let prefix = config.databaseName + "/documents/squadRosters/"
        var expected = Dictionary(uniqueKeysWithValues: ids.map { (prefix + $0, $0) })
        let endpoint = URL(string: config.firestoreURL.absoluteString + ":batchGet")!
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["documents": ids.map { prefix + $0 }])
        let (data, status) = try await account.authorized(request)
        try check(status)
        struct ResultRow: Decodable {
            let found: Document?
            let missing: String?
        }
        guard let rows = try? JSONDecoder().decode([ResultRow].self, from: data),
              rows.count == ids.count else { throw CaseServiceIssue.invalidResponse }
        var seats: [String: Seats] = [:]
        for row in rows {
            guard (row.found == nil) != (row.missing == nil),
                  let path = row.found?.name ?? row.missing, let id = expected.removeValue(forKey: path) else {
                throw CaseServiceIssue.invalidResponse
            }
            seats[id] = row.found?.seats ?? Seats(members: [], waiting: [], version: nil)
        }
        return seats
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
        guard FirebaseSquadCatalog.supports(squad), lounge == "voice-" + squad else {
            throw CaseServiceIssue.invalidInput("Choose a catalog squad.")
        }
        let session = account.sessionRevision
        try requireSession(session)
        // Retain the seat if the lounge cleanup fails, so the player can retry.
        try await FirebaseLoungeService(account: account).setJoined(false, room: lounge)
        try requireSession(session)
        let result = try await change(squad) { state, uid, _ in
            guard let i = state.members.firstIndex(of: uid) else { return }
            state.members.remove(at: i)
            if !state.waiting.isEmpty { state.members.append(state.waiting.removeFirst()) }
        }
        try requireSession(session)
        try await waitForGrant(squad, granted: false)
        return result
    }

    private func change(_ squad: String, edit: (inout Seats, String, Int) throws -> Void) async throws -> Roster {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        let session = account.sessionRevision
        let capacity: Int
        if let fixed = FirebaseSquadCatalog.capacities[squad] { capacity = fixed }
        else { capacity = try await FirebaseSquadDirectory(account: account).listing(squad).capacity }
        for _ in 0..<8 {
            try requireSession(session)
            let before = try await read(squad)
            try requireSession(session)
            var next = before
            try edit(&next, uid, capacity)
            if next == before { return next.view(for: uid) }
            do {
                let saved = try await save(next, squad: squad)
                try requireSession(session)
                if saved { return next.view(for: uid) }
            } catch IdentityIssue.unavailable {
                // A lost acknowledgment can leave the write committed. Never submit it
                // again on that assumption. Verify this exact transition once as the user.
                try requireSession(session)
                let verified = try await read(squad)
                try requireSession(session)
                guard let version = verified.version, !version.isEmpty, version != before.version,
                      verified.members == next.members, verified.waiting == next.waiting else {
                    throw IdentityIssue.unavailable
                }
                return verified.view(for: uid)
            } catch CaseServiceIssue.denied {
                // Firestore can evaluate rules before checking the version. A new
                // roster can explain a full squad, but never turn denial into success.
                try requireSession(session)
                var latest = try await read(squad)
                try requireSession(session)
                if latest.version != before.version {
                    try edit(&latest, uid, capacity)
                }
                throw CaseServiceIssue.denied
            }
        }
        throw CaseServiceIssue.invalidInput("The squad changed again. Refresh and try once more.")
    }

    private func read(_ squad: String) async throws -> Seats {
        guard FirebaseSquadCatalog.supports(squad) else { throw CaseServiceIssue.invalidInput("Choose a catalog squad.") }
        let url = account.configuration.firestoreURL.appendingPathComponent("squadRosters").appendingPathComponent(squad)
        let (data, status) = try await account.authorized(URLRequest(url: url))
        if status == 404 { return Seats(members: [], waiting: [], version: nil) }
        try check(status)
        guard let doc = try? JSONDecoder().decode(Document.self, from: data) else { throw CaseServiceIssue.invalidResponse }
        if let name = doc.name, name != account.configuration.databaseName + "/documents/squadRosters/" + squad {
            throw CaseServiceIssue.invalidResponse
        }
        return doc.seats
    }

    private struct Strings: Decodable {
        struct Elements: Decodable {
            struct Element: Decodable { let stringValue: String }
            let values: [Element]?
        }
        let arrayValue: Elements
        var values: [String] { (arrayValue.values ?? []).map(\.stringValue) }
    }
    private struct Document: Decodable {
        struct Fields: Decodable { let members: Strings; let waiting: Strings? }
        let name: String?
        let fields: Fields
        let updateTime: String
        var seats: Seats {
            Seats(members: fields.members.values, waiting: fields.waiting?.values ?? [], version: updateTime)
        }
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
            // Never reinterpret a denial as a retryable contention response.
            if status == 401 || status == 403 { throw CaseServiceIssue.denied }
            struct Response: Decodable { struct Detail: Decodable { let status: String }; let error: Detail }
            let code = (try? JSONDecoder().decode(Response.self, from: body))?.error.status
            if ["ABORTED", "ALREADY_EXISTS", "FAILED_PRECONDITION"].contains(code) { return false }
            if [408, 500, 502, 503, 504].contains(status) { throw IdentityIssue.unavailable }
            try check(status)
        }
        return true
    }

    private func check(_ status: Int) throws {
        if status == 401 || status == 403 { throw CaseServiceIssue.denied }
        guard status == 200 else { throw CaseServiceIssue.unavailable }
    }
}

/// One outstanding operation per detail screen. Grant access only on a
/// matching room and a current, authenticated, confirmed membership.
@MainActor
struct SquadSeatState {
    typealias Roster = FirebaseSquadMembership.Roster
    enum Operation: Equatable { case refresh, join, wait, withdraw, leave, open }
    private(set) var roster: Roster?
    private(set) var operation: Operation?
    private(set) var revision = UUID()
    private(set) var promoted = false

    struct Departure: Equatable {
        fileprivate let id = UUID()
        let owner: String
        let squad: String
        let room: String
    }
    private(set) var departure: Departure?
    private(set) var leavingOwner: String?

    mutating func askToLeave(owner: String, squad: String, room: String) -> Bool {
        guard !owner.isEmpty, operation == nil, departure == nil,
              permits(squad: squad, room: room) else { return false }
        departure = Departure(owner: owner, squad: squad, room: room)
        return true
    }

    mutating func stay() { departure = nil }

    mutating func confirmLeave(_ request: Departure, owner: String?, squad: String, room: String) -> UUID? {
        guard request == departure else { return nil }
        departure = nil
        guard operation == nil, request.owner == owner, request.squad == squad, request.room == room,
              permits(squad: squad, room: room) else { return nil }
        leavingOwner = request.owner
        operation = .leave
        revision = UUID()
        return revision
    }

    mutating func begin(_ operation: Operation) -> UUID? {
        guard self.operation == nil, departure == nil, operation != .leave else { return nil }
        if operation == .join && (roster?.joined != false || roster?.position != nil) { return nil }
        if operation == .open && roster?.joined != true { return nil }
        self.operation = operation
        revision = UUID()
        return revision
    }

    @discardableResult
    mutating func finish(_ token: UUID, roster next: Roster?) -> Bool {
        guard revision == token, operation != nil else { return false }
        promoted = roster?.position != nil && next?.joined == true
        roster = next
        operation = nil
        leavingOwner = nil
        revision = UUID()
        return true
    }

    func permits(squad: String, room: String) -> Bool {
        roster?.joined == true && roster?.position == nil && FirebaseSquadCatalog.squad(forRoom: room) == squad
    }
}
