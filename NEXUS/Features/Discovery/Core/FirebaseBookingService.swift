import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

nonisolated struct ConnectedBooking: Identifiable, Equatable, Sendable {
    let id: String
    let coachUID: String
    let playerUID: String
    let slotID: String
    let startEpoch: Int
    let minutes: Int
    let focus: String
    let status: String
    let createdAt: String
    var version: String? = nil
    var previousStart: Int? = nil
    var previousMinutes: Int? = nil

    var start: Date { Date(timeIntervalSince1970: Double(startEpoch)) }
    var end: Date { start.addingTimeInterval(Double(minutes) * 60) }

    func overlaps(_ interval: DateInterval?) -> Bool {
        guard let interval else { return true }
        return start < interval.end && interval.start < end
    }

    static func completedMinutes(for coach: String, sessions: [Self]) -> [Int] {
        var seen = Set<String>()
        return sessions.compactMap { session in
            guard session.coachUID == coach, session.status == "completed", seen.insert(session.id).inserted else { return nil }
            return session.minutes
        }
    }
}

nonisolated struct BookingReservationOutcome: Equatable, Sendable {
    let booking: ConnectedBooking
    let replayed: Bool
}

nonisolated enum BookingServiceIssue: LocalizedError, Equatable {
    case invalidInput(String), denied, slotUnavailable, requestConflict, missing, unavailable, invalidResponse
    var errorDescription: String? {
        switch self {
        case .invalidInput(let message): message
        case .denied: "This account cannot perform that booking action."
        case .slotUnavailable: "That coaching slot was just taken. Choose another open time."
        case .requestConflict: "This request identifier was already used with different booking details."
        case .missing: "No booking record was found."
        case .unavailable: "The booking service is unavailable. Check the connection and retry."
        case .invalidResponse: "The server returned an unreadable booking record."
        }
    }
}

@MainActor
struct FirebaseBookingService {
    let account: FirebaseIdentityService
    private var configuration: FirebaseConfiguration { account.configuration }
    private var documentPrefix: String { configuration.databaseName + "/documents/" }

    func reserve(requestID: UUID, coachUID: String, slotID: String, start: Date, minutes: Int, focus: String) async throws -> BookingReservationOutcome {
        guard let playerUID = account.identity?.userID else { throw IdentityIssue.signInAgain }
        let trimmedFocus = focus.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSlot = slotID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard FirebaseIdentityService.validUID(coachUID), coachUID != playerUID,
              coachUID.range(of: #"^[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil else {
            throw BookingServiceIssue.invalidInput("Choose a valid coach account.")
        }
        guard trimmedSlot.range(of: #"^[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil else {
            throw BookingServiceIssue.invalidInput("Choose a valid coaching slot.")
        }
        guard !trimmedFocus.isEmpty, trimmedFocus.unicodeScalars.count <= 160 else {
            throw BookingServiceIssue.invalidInput("Describe your training goal in 1–160 characters.")
        }
        let seconds = start.timeIntervalSince1970
        guard [30, 45, 60].contains(minutes), seconds.isFinite, seconds > 0, seconds < Double(Int.max - 3600),
              seconds.truncatingRemainder(dividingBy: 900) == 0 else {
            throw BookingServiceIssue.invalidInput("Choose a 15-minute start time and a 30, 45 or 60 minute duration.")
        }
        let startEpoch = Int(seconds)
        let id = requestID.uuidString
        let writes = reservationWrites(
            requestID: id, coachUID: coachUID, playerUID: playerUID,
            slotID: trimmedSlot, startEpoch: startEpoch, minutes: minutes, focus: trimmedFocus
        )
        do {
            try await commit(writes)
            let saved = try await booking(id: id)
            return BookingReservationOutcome(booking: saved, replayed: false)
        } catch let issue as BookingServiceIssue where issue == .slotUnavailable || issue == .denied {
            if let existing = try? await booking(id: id), existing.playerUID == playerUID {
                let matches = existing.coachUID == coachUID && existing.slotID == trimmedSlot
                    && existing.startEpoch == startEpoch && existing.minutes == minutes && existing.focus == trimmedFocus
                if matches { return BookingReservationOutcome(booking: existing, replayed: true) }
                throw BookingServiceIssue.requestConflict
            }
            if issue == .denied, let available = try? await openings(coach: coachUID),
               !available.contains(where: { $0.id == trimmedSlot }) { throw BookingServiceIssue.slotUnavailable }
            throw issue
        }
    }

    struct Coach: Identifiable, Equatable {
        let id: String
        let name: String
        let game: String
    }
    struct Opening: Identifiable, Equatable {
        let id: String
        let start: Date
        let minutes: Int
    }

    struct Draft {
        var opening: Opening? { didSet { if opening != oldValue { requestID = UUID() } } }
        var focus = "" { didSet { if focus != oldValue { requestID = UUID() } } }
        private(set) var requestID = UUID()

        /// A time change starts a new request but keeps what the player wants to practise.
        mutating func refresh(from openings: [Opening]) {
            if let opening, !openings.contains(opening) { self.opening = nil }
        }
    }

    func coaches() async throws -> [Coach] {
        try await documents(collection: "coachDirectory", field: "published", value: ["booleanValue": true]).map { doc in
            guard let name = doc.fields["displayName"]?.stringValue, let game = doc.fields["game"]?.stringValue else {
                throw BookingServiceIssue.invalidResponse
            }
            return Coach(id: doc.id, name: name, game: game)
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    func openings(coach: String, replacing booking: ConnectedBooking? = nil) async throws -> [Opening] {
        guard FirebaseIdentityService.validUID(coach) else { throw BookingServiceIssue.invalidResponse }
        if let booking {
            guard booking.coachUID == coach, let uid = account.identity?.userID,
                  uid == booking.playerUID || uid == booking.coachUID else { throw BookingServiceIssue.denied }
        }
        let candidates = try await documents(collection: "openings", parent: "coachDirectory/" + coach,
                                             field: "available", value: ["booleanValue": true]).map { doc in
            guard let raw = doc.fields["startEpoch"]?.integerValue, let start = Int(raw),
                  let length = doc.fields["minutes"]?.integerValue, let minutes = Int(length),
                  [30, 45, 60].contains(minutes), doc.id == raw else { throw BookingServiceIssue.invalidResponse }
            return Opening(id: doc.id, start: Date(timeIntervalSince1970: Double(start)), minutes: minutes)
        }.filter { $0.start > Date() }.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        var available: [Opening] = []
        for opening in candidates {
            if try await isFree(opening, coach: coach, replacing: booking) { available.append(opening) }
        }
        return available
    }

    private func isFree(_ opening: Opening, coach: String, replacing booking: ConnectedBooking?) async throws -> Bool {
        let start = Int(opening.start.timeIntervalSince1970)
        guard let viewer = account.identity?.userID else { throw IdentityIssue.signInAgain }
        let participants = Set([coach, viewer])
        let quarters = (0..<(opening.minutes / 15)).map { start + $0 * 900 }.filter { epoch in
            guard let booking else { return true }
            return epoch < booking.startEpoch || epoch >= booking.startEpoch + booking.minutes * 60
        }
        if quarters.isEmpty { return true }
        let paths = participants.flatMap { uid in quarters.map { documentPrefix + "coachDirectory/\(uid)/occupied/\($0)" } }
        var request = URLRequest(url: URL(string: configuration.firestoreURL.absoluteString + ":batchGet")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["documents": paths])
        struct Row: Decodable {
            struct Marker: Decodable { let name: String }
            let found: Marker?
            let missing: String?
        }
        let data = try await send(request)
        let rows = try decode([Row].self, data: data)
        guard Set(rows.compactMap { $0.found?.name ?? $0.missing }) == Set(paths) else {
            throw BookingServiceIssue.invalidResponse
        }
        return rows.allSatisfy { $0.missing != nil }
    }

    func publish(start: Date, minutes: Int) async throws {
        guard let coach = account.identity, coach.isCoach else { throw BookingServiceIssue.denied }
        let seconds = start.timeIntervalSince1970
        guard seconds.isFinite, seconds > Date.now.timeIntervalSince1970, seconds < Double(Int.max - 3600),
              seconds.truncatingRemainder(dividingBy: 900) == 0, [30, 45, 60].contains(minutes) else {
            throw BookingServiceIssue.invalidInput("Choose a future quarter-hour and a supported duration.")
        }
        let epoch = Int(seconds)
        let path = "coachDirectory/\(coach.userID)/openings/\(epoch)"
        try await commit([["update": ["name": documentPrefix + path,
            "fields": ["startEpoch": ["integerValue": String(epoch)], "minutes": ["integerValue": String(minutes)],
                       "available": ["booleanValue": true]]], "currentDocument": ["exists": false]]])
    }

    func withdraw(opening: Opening) async throws {
        guard let coach = account.identity, coach.isCoach, FirebaseIdentityService.validUID(opening.id) else {
            throw BookingServiceIssue.denied
        }
        try await commit([["delete": documentPrefix + "coachDirectory/\(coach.userID)/openings/\(opening.id)"]])
    }

    func sessions(asCoach: Bool) async throws -> [ConnectedBooking] {
        guard let actor = account.identity, !asCoach || actor.isCoach else { throw BookingServiceIssue.denied }
        return try await documents(collection: "bookings", field: asCoach ? "coachUID" : "playerUID",
                                   value: ["stringValue": actor.userID]).map { try parse($0, expectedID: $0.id) }
            .sorted { ($0.startEpoch, $0.id) < ($1.startEpoch, $1.id) }
    }

    enum Action: String { case confirm = "confirmed", cancel = "cancelled", complete = "completed" }

    func change(_ booking: ConnectedBooking, to action: Action) async throws -> ConnectedBooking {
        guard let actor = account.identity, actor.userID == booking.playerUID || actor.userID == booking.coachUID,
              action == .cancel || (actor.isCoach && actor.userID == booking.coachUID) else {
            throw BookingServiceIssue.denied
        }
        var writes: [[String: Any]] = [[
            "update": ["name": documentPrefix + "bookings/" + booking.id, "fields": ["status": ["stringValue": action.rawValue]]],
            "updateMask": ["fieldPaths": ["status"]], "currentDocument": booking.version.map { ["updateTime": $0] as [String: Any] } ?? ["exists": true],
            "updateTransforms": [["fieldPath": "updatedAt", "setToServerValue": "REQUEST_TIME"]]
        ]]
        if action == .cancel {
            writes.append(markOpening(coach: booking.coachUID, slot: booking.slotID, available: true))
            for index in 0..<(booking.minutes / 15) {
                let bucket = booking.startEpoch + index * 900
                for uid in [booking.coachUID, booking.playerUID] {
                    writes.append(["delete": documentPrefix + "participantLocks/\(uid)__\(bucket)"])
                    writes.append(["delete": documentPrefix + "coachDirectory/\(uid)/occupied/\(bucket)"])
                }
            }
        }
        do { try await commit(writes) }
        catch {
            if let saved = try? await self.booking(id: booking.id), saved.status == action.rawValue,
               saved.slotID == booking.slotID, saved.minutes == booking.minutes { return saved }
            throw error
        }
        return try await self.booking(id: booking.id)
    }

    /// Holding the replacement and changing the shared receipt is atomic. Releasing the former
    /// quarters is a second idempotent commit so even a full hour fits the rules' read budget.
    func reschedule(_ expected: ConnectedBooking, to opening: Opening) async throws -> ConnectedBooking {
        let saved = try await holdReschedule(expected, to: opening)
        guard saved.previousStart != nil else { return saved }
        do { return try await finishReschedule(saved) }
        catch { return try await booking(id: expected.id) }
    }

    func holdReschedule(_ expected: ConnectedBooking, to opening: Opening) async throws -> ConnectedBooking {
        guard let actor = account.identity else { throw IdentityIssue.signInAgain }
        guard actor.userID == expected.playerUID || (actor.isCoach && actor.userID == expected.coachUID) else {
            throw BookingServiceIssue.denied
        }
        guard let version = expected.version, expected.previousStart == nil,
              ["requested", "confirmed"].contains(expected.status), expected.start > .now,
              opening.start > .now, [30, 45, 60].contains(opening.minutes),
              let start = Int(opening.id), start > 0, start < Int.max - 3600, start % 900 == 0,
              Double(start) == opening.start.timeIntervalSince1970, start != expected.startEpoch else {
            throw BookingServiceIssue.invalidInput("Choose a different future opening for this session.")
        }
        let status = actor.userID == expected.coachUID ? "confirmed" : "requested"
        let fields = ["slotID": ["stringValue": opening.id], "startEpoch": ["integerValue": String(start)],
                      "minutes": ["integerValue": String(opening.minutes)], "status": ["stringValue": status],
                      "previousStart": ["integerValue": String(expected.startEpoch)],
                      "previousMinutes": ["integerValue": String(expected.minutes)]]
        var writes: [[String: Any]] = [["update": ["name": documentPrefix + "bookings/" + expected.id, "fields": fields],
                                        "updateMask": ["fieldPaths": Array(fields.keys)],
                                        "currentDocument": ["updateTime": version],
                                        "updateTransforms": [["fieldPath": "movedAt", "setToServerValue": "REQUEST_TIME"]]],
                                       markOpening(coach: expected.coachUID, slot: opening.id, available: false)]
        let old = Self.quarters(start: expected.startEpoch, minutes: expected.minutes)
        let new = Self.quarters(start: start, minutes: opening.minutes)
        writes += holdQuarters(id: expected.id, coachUID: expected.coachUID, playerUID: expected.playerUID,
                               startEpoch: start, quarters: new.subtracting(old))
        do { try await commit(writes) }
        catch {
            // Only the same destination on the same private receipt can satisfy a replay.
            let saved = try await booking(id: expected.id)
            guard saved.slotID == opening.id, saved.minutes == opening.minutes, ["requested","confirmed"].contains(saved.status) else {
                if saved.version != version {
                    throw BookingServiceIssue.invalidInput("This session changed. Refresh it before choosing another time.")
                }
                if (error as? BookingServiceIssue) == .denied || (error as? BookingServiceIssue) == .slotUnavailable {
                    throw BookingServiceIssue.slotUnavailable
                }
                throw error
            }
        }
        return try await booking(id: expected.id)
    }

    func finishReschedule(_ booking: ConnectedBooking) async throws -> ConnectedBooking {
        guard let previous = booking.previousStart, let minutes = booking.previousMinutes else { return booking }
        guard let uid = account.identity?.userID, uid == booking.playerUID || uid == booking.coachUID,
              let version = booking.version, [30, 45, 60].contains(minutes) else { throw BookingServiceIssue.denied }
        let release = Self.quarters(start: previous, minutes: minutes)
            .subtracting(Self.quarters(start: booking.startEpoch, minutes: booking.minutes))
        var writes: [[String: Any]] = [["update": ["name": documentPrefix + "bookings/" + booking.id, "fields": [:]],
                                        "updateMask": ["fieldPaths": ["previousStart", "previousMinutes"]],
                                        "currentDocument": ["updateTime": version]],
                                       markOpening(coach: booking.coachUID, slot: String(previous), available: true)]
        for epoch in release.sorted() {
            for participant in [booking.coachUID, booking.playerUID] {
                writes.append(["delete": documentPrefix + "participantLocks/\(participant)__\(epoch)"])
                writes.append(["delete": documentPrefix + "coachDirectory/\(participant)/occupied/\(epoch)"])
            }
        }
        do { try await commit(writes) }
        catch {
            if let saved = try? await self.booking(id: booking.id), saved.previousStart == nil { return saved }
            throw error
        }
        return try await self.booking(id: booking.id)
    }

    private func markOpening(coach: String, slot: String, available: Bool) -> [String: Any] {
        ["update": ["name": documentPrefix + "coachDirectory/\(coach)/openings/\(slot)",
                    "fields": ["available": ["booleanValue": available]]],
         "updateMask": ["fieldPaths": ["available"]], "currentDocument": ["exists": true]]
    }

    private func documents(collection: String, parent: String = "", field: String, value: [String: Any]) async throws -> [WireDocument] {
        let base = parent.isEmpty ? configuration.firestoreURL : configuration.firestoreURL.appendingPathComponent(parent)
        guard let url = URL(string: base.absoluteString + ":runQuery") else { throw BookingServiceIssue.invalidResponse }
        struct Row: Decodable { let document: WireDocument? }
        var result: [WireDocument] = []
        var cursor: String?
        repeat {
            var query: [String: Any] = [
                "from": [["collectionId": collection]], "limit": 50,
                "where": ["fieldFilter": ["field": ["fieldPath": field], "op": "EQUAL", "value": value]],
                "orderBy": [["field": ["fieldPath": "__name__"], "direction": "ASCENDING"]]
            ]
            if let cursor { query["startAt"] = ["values": [["referenceValue": cursor]], "before": false] }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["structuredQuery": query])
            let data = try await send(request)
            let page = try decode([Row].self, data: data).compactMap(\.document)
            guard page.count <= 50, page.isEmpty || page.last?.name != cursor else { throw BookingServiceIssue.invalidResponse }
            result.append(contentsOf: page)
            cursor = page.count == 50 ? page.last?.name : nil
        } while cursor != nil
        return result
    }

    func booking(id: String) async throws -> ConnectedBooking {
        guard FirebaseIdentityService.validUID(id) else { throw BookingServiceIssue.invalidInput("Enter a valid booking ID.") }
        let url = configuration.firestoreURL.appendingPathComponent("bookings").appendingPathComponent(id)
        let data = try await send(URLRequest(url: url))
        return try parse(decode(WireDocument.self, data: data), expectedID: id)
    }

    private func reservationWrites(requestID: String, coachUID: String, playerUID: String,
                                   slotID: String, startEpoch: Int, minutes: Int, focus: String) -> [[String: Any]] {
        let bookingFields: [String: Any] = [
            "requestID": ["stringValue": requestID],
            "coachUID": ["stringValue": coachUID],
            "playerUID": ["stringValue": playerUID],
            "slotID": ["stringValue": slotID],
            "startEpoch": ["integerValue": String(startEpoch)],
            "minutes": ["integerValue": String(minutes)],
            "focus": ["stringValue": focus],
            "status": ["stringValue": "requested"]
        ]
        var ops: [[String: Any]] = [createOp(path: "bookings/\(requestID)", fields: bookingFields)]
        ops.append(markOpening(coach: coachUID, slot: slotID, available: false))
        ops += holdQuarters(id: requestID, coachUID: coachUID, playerUID: playerUID, startEpoch: startEpoch,
                           quarters: Self.quarters(start: startEpoch, minutes: minutes))
        return ops
    }

    private static func quarters(start: Int, minutes: Int) -> Set<Int> {
        Set((0..<(minutes / 15)).map { start + $0 * 900 })
    }

    private func holdQuarters(id requestID: String, coachUID: String, playerUID: String, startEpoch: Int,
                              quarters: Set<Int>) -> [[String: Any]] {
        var ops: [[String: Any]] = []
        for bucket in quarters.sorted() {
            let lockFields: [String: Any] = [
                "bookingID": ["stringValue": requestID],
                "coachUID": ["stringValue": coachUID],
                "playerUID": ["stringValue": playerUID],
                "startEpoch": ["integerValue": String(startEpoch)],
                "bucketEpoch": ["integerValue": String(bucket)]
            ]
            for uid in [coachUID, playerUID] {
                ops.append(createOp(path: "participantLocks/\(uid)__\(bucket)", fields: lockFields))
                ops.append(["update": ["name": documentPrefix + "coachDirectory/\(uid)/occupied/\(bucket)",
                                       "fields": ["busy": ["booleanValue": true]]],
                            "currentDocument": ["exists": false]])
            }
        }
        return ops
    }

    private func createOp(path: String, fields: [String: Any]) -> [String: Any] {
        [
            "update": ["name": documentPrefix + path, "fields": fields],
            "currentDocument": ["exists": false],
            "updateTransforms": [["fieldPath": "createdAt", "setToServerValue": "REQUEST_TIME"]]
        ]
    }

    private func commit(_ writes: [[String: Any]]) async throws {
        let url = URL(string: configuration.firestoreURL.absoluteString + ":commit")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["writes": writes])
        let data = try await send(request)
        struct Reply: Decodable { let commitTime: String }
        guard try !decode(Reply.self, data: data).commitTime.isEmpty else { throw BookingServiceIssue.invalidResponse }
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, status) = try await account.authorized(request)
        if (200..<300).contains(status) { return data }
        struct Failure: Decodable { struct Detail: Decodable { let status: String }; let error: Detail }
        let code = (try? JSONDecoder().decode(Failure.self, from: data))?.error.status
        if status == 409 || status == 412 || ["ALREADY_EXISTS", "FAILED_PRECONDITION", "ABORTED"].contains(code) {
            throw BookingServiceIssue.slotUnavailable
        }
        if status == 403 { throw BookingServiceIssue.denied }
        if status == 404 { throw BookingServiceIssue.missing }
        if status == 400 { throw BookingServiceIssue.invalidResponse }
        throw BookingServiceIssue.unavailable
    }

    private struct WireDocument: Decodable {
        struct Field: Decodable { let stringValue: String?; let integerValue: String?; let timestampValue: String? }
        let name: String
        let updateTime: String?
        let fields: [String: Field]
        var id: String { name.components(separatedBy: "/").last ?? "" }
    }

    private func decode<T: Decodable>(_ type: T.Type, data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw BookingServiceIssue.invalidResponse }
    }

    private func parse(_ doc: WireDocument, expectedID: String) throws -> ConnectedBooking {
        let prefix = documentPrefix + "bookings/"
        guard doc.name == prefix + expectedID,
              let coachUID = doc.fields["coachUID"]?.stringValue,
              let playerUID = doc.fields["playerUID"]?.stringValue,
              let slotID = doc.fields["slotID"]?.stringValue,
              let startText = doc.fields["startEpoch"]?.integerValue, let startEpoch = Int(startText),
              let minText = doc.fields["minutes"]?.integerValue, let minutes = Int(minText), [30, 45, 60].contains(minutes),
              let focus = doc.fields["focus"]?.stringValue,
              let status = doc.fields["status"]?.stringValue,
              let createdAt = doc.fields["createdAt"]?.timestampValue else {
            throw BookingServiceIssue.invalidResponse
        }
        return ConnectedBooking(id: expectedID, coachUID: coachUID, playerUID: playerUID, slotID: slotID,
                                startEpoch: startEpoch, minutes: minutes, focus: focus, status: status, createdAt: createdAt, version: doc.updateTime,
                                previousStart: doc.fields["previousStart"]?.integerValue.flatMap(Int.init),
                                previousMinutes: doc.fields["previousMinutes"]?.integerValue.flatMap(Int.init))
    }
}
