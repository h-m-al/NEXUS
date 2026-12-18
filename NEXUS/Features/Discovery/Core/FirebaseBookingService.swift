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
    var hourlyFils: Int? = nil
    var priceFils: Int? = nil
    var rating: Int? = nil
    var feedback: String? = nil

    var start: Date { Date(timeIntervalSince1970: Double(startEpoch)) }
    var end: Date { start.addingTimeInterval(Double(minutes) * 60) }

    enum Scope: String, CaseIterable {
        case all = "All", upcoming = "Upcoming", past = "Past"

        func includes(_ booking: ConnectedBooking, now: Date) -> Bool {
            switch self {
            case .all: true
            case .upcoming: booking.status == "requested" ? booking.start > now : booking.status == "confirmed" && booking.end > now
            case .past: booking.end <= now || booking.status == "completed"
            }
        }
    }

    func statusLabel(at now: Date) -> String {
        if status == "requested" { return start <= now ? "Request expired" : "Pending coach confirmation" }
        return status.capitalized
    }

    func newlyConfirmed(since old: Self) -> Bool {
        id == old.id && coachUID == old.coachUID && playerUID == old.playerUID &&
            old.status == "requested" && status == "confirmed"
    }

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
    case invalidInput(String), denied, rateChanged, slotUnavailable, requestConflict, missing, unavailable, invalidResponse
    var errorDescription: String? {
        switch self {
        case .invalidInput(let message): message
        case .denied: "This account cannot perform that booking action."
        case .rateChanged: "The coaching offer changed. Review the current price and confirm again."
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

    func reserve(requestID: UUID, coachUID: String, slotID: String, start: Date, minutes: Int, focus: String, hourlyFils: Int? = nil) async throws -> BookingReservationOutcome {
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
        if let hourlyFils, Self.quote(hourlyFils: hourlyFils, minutes: minutes) == nil {
            throw BookingServiceIssue.invalidInput("Choose a valid coaching offer.")
        }
        let startEpoch = Int(seconds)
        let id = requestID.uuidString
        let writes = reservationWrites(
            requestID: id, coachUID: coachUID, playerUID: playerUID,
            slotID: trimmedSlot, startEpoch: startEpoch, minutes: minutes, focus: trimmedFocus, hourlyFils: hourlyFils
        )
        do {
            try await commit(writes)
            let saved = try await booking(id: id)
            return BookingReservationOutcome(booking: saved, replayed: false)
        } catch let issue as BookingServiceIssue where issue == .slotUnavailable || issue == .denied {
            if let existing = try? await booking(id: id), existing.playerUID == playerUID {
                let matches = existing.coachUID == coachUID && existing.slotID == trimmedSlot
                    && existing.startEpoch == startEpoch && existing.minutes == minutes && existing.focus == trimmedFocus && existing.hourlyFils == hourlyFils
                if matches { return BookingReservationOutcome(booking: existing, replayed: true) }
                throw BookingServiceIssue.requestConflict
            }
            if issue == .denied, let listing = try? await coach(id: coachUID), listing.hourlyFils != hourlyFils {
                throw BookingServiceIssue.rateChanged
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
        var headline: String? = nil
        var hourlyFils: Int? = nil
        var version: String? = nil
    }
    struct Opening: Identifiable, Equatable {
        let id: String
        let start: Date
        let minutes: Int
        var version: String? = nil

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.start == rhs.start && lhs.minutes == rhs.minutes }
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
        try await documents(collection: "coachDirectory", field: "published", value: ["booleanValue": true])
            .map(parseCoach).sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    private func parseCoach(_ doc: WireDocument) throws -> Coach {
        guard let name = doc.fields["displayName"]?.stringValue, let game = doc.fields["game"]?.stringValue else {
            throw BookingServiceIssue.invalidResponse
        }
        return Coach(id: doc.id, name: name, game: game, headline: doc.fields["headline"]?.stringValue,
                     hourlyFils: doc.fields["hourlyFils"]?.integerValue.flatMap(Int.init), version: doc.updateTime)
    }

    func coach(id: String) async throws -> Coach {
        guard FirebaseIdentityService.validUID(id) else { throw BookingServiceIssue.invalidResponse }
        let data = try await send(URLRequest(url: configuration.firestoreURL.appendingPathComponent("coachDirectory/" + id)))
        return try parseCoach(decode(WireDocument.self, data: data))
    }

    static func quote(hourlyFils: Int, minutes: Int) -> Int? {
        guard (0...1_000_000_000).contains(hourlyFils), [30, 45, 60].contains(minutes) else { return nil }
        return hourlyFils * minutes / 60
    }

    static func rateFils(_ input: String) -> Int? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.components(separatedBy: CharacterSet(charactersIn: ".,٫"))
        func digits(_ text: String) -> String? {
            let values = text.compactMap(\.wholeNumberValue)
            guard values.count == text.count, values.allSatisfy({ (0...9).contains($0) }) else { return nil }
            return values.map(String.init).joined()
        }
        guard (1...2).contains(parts.count), (1...7).contains(parts[0].count), let whole = digits(parts[0]).flatMap(Int.init),
              parts.count == 1 || (1...3).contains(parts[1].count) else { return nil }
        let fraction = parts.count == 2 ? parts[1] : ""
        guard let decimals = digits(fraction), let fils = Int(decimals + String(repeating: "0", count: 3 - decimals.count)) else { return nil }
        let total = whole * 1000 + fils
        return total <= 1_000_000_000 ? total : nil
    }

    func saveOffer(_ original: Coach, headline: String, hourlyFils: Int) async throws -> Coach {
        guard let actor = account.identity, actor.isCoach, actor.userID == original.id else { throw BookingServiceIssue.denied }
        let text = headline.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let version = original.version, (1...160).contains(text.unicodeScalars.count), !text.contains(where: \.isNewline),
              Self.quote(hourlyFils: hourlyFils, minutes: 60) != nil else {
            throw BookingServiceIssue.invalidInput("Enter one line describing your offer and a valid BD hourly rate.")
        }
        do {
            try await commit([["update": ["name": documentPrefix + "coachDirectory/" + actor.userID,
                                          "fields": ["headline": ["stringValue": text], "hourlyFils": ["integerValue": String(hourlyFils)]]],
                               "updateMask": ["fieldPaths": ["headline", "hourlyFils"]], "currentDocument": ["updateTime": version]]])
        } catch BookingServiceIssue.slotUnavailable {
            throw BookingServiceIssue.invalidInput("This offer changed. Close it and refresh before editing again.")
        }
        return try await coach(id: actor.userID)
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
            return Opening(id: doc.id, start: Date(timeIntervalSince1970: Double(start)), minutes: minutes, version: doc.updateTime)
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
        try await commit([openingWrite(start: start, minutes: minutes)])
    }

    private func openingWrite(start: Date, minutes: Int) throws -> [String: Any] {
        guard let coach = account.identity, coach.isCoach else { throw BookingServiceIssue.denied }
        let seconds = start.timeIntervalSince1970
        guard seconds.isFinite, seconds > Date.now.timeIntervalSince1970, seconds < Double(Int.max - 3600),
              seconds.truncatingRemainder(dividingBy: 900) == 0, [30, 45, 60].contains(minutes) else {
            throw BookingServiceIssue.invalidInput("Choose a future quarter-hour and a supported duration.")
        }
        let epoch = Int(seconds)
        let path = "coachDirectory/\(coach.userID)/openings/\(epoch)"
        return ["update": ["name": documentPrefix + path,
            "fields": ["startEpoch": ["integerValue": String(epoch)], "minutes": ["integerValue": String(minutes)],
                       "available": ["booleanValue": true]]], "currentDocument": ["exists": false]]
    }

    func editOpening(_ original: Opening, start: Date, minutes: Int) async throws {
        guard let coach = account.identity, coach.isCoach, let version = original.version,
              FirebaseIdentityService.validUID(original.id) else { throw BookingServiceIssue.denied }
        let create = try openingWrite(start: start, minutes: minutes)
        let old = documentPrefix + "coachDirectory/\(coach.userID)/openings/\(original.id)"
        if start == original.start {
            try await commit([["update": ["name": old, "fields": ["minutes": ["integerValue": String(minutes)]]],
                               "updateMask": ["fieldPaths": ["minutes"]], "currentDocument": ["updateTime": version]]])
        } else {
            try await commit([["delete": old, "currentDocument": ["updateTime": version]], create])
        }
    }

    func withdraw(opening: Opening) async throws {
        guard let coach = account.identity, coach.isCoach, FirebaseIdentityService.validUID(opening.id) else {
            throw BookingServiceIssue.denied
        }
        var write: [String: Any] = ["delete": documentPrefix + "coachDirectory/\(coach.userID)/openings/\(opening.id)"]
        if let version = opening.version { write["currentDocument"] = ["updateTime": version] }
        try await commit([write])
    }

    func sessions(asCoach: Bool) async throws -> [ConnectedBooking] {
        guard let actor = account.identity, !asCoach || actor.isCoach else { throw BookingServiceIssue.denied }
        return try await documents(collection: "bookings", field: asCoach ? "coachUID" : "playerUID",
                                   value: ["stringValue": actor.userID]).map { try parse($0, expectedID: $0.id) }
            .sorted { ($0.startEpoch, $0.id) < ($1.startEpoch, $1.id) }
    }

    struct PublicProgress: Equatable {
        var completed = 0
        var minutes = 0
        var reviews = 0
        var stars = 0
        var recommended = 0
    }

    func publicProgress(coach: String) async throws -> PublicProgress {
        guard FirebaseIdentityService.validUID(coach) else { throw BookingServiceIssue.invalidResponse }
        let url = configuration.firestoreURL.appendingPathComponent("coachDirectory/\(coach)/achievements/summary")
        do {
            let doc = try decode(WireDocument.self, data: await send(URLRequest(url: url)))
            func count(_ key: String) throws -> Int {
                guard let raw = doc.fields[key]?.integerValue, let value = Int(raw), value >= 0 else { throw BookingServiceIssue.invalidResponse }
                return value
            }
            return try PublicProgress(completed: count("completed"), minutes: count("minutes"), reviews: count("reviews"),
                                      stars: count("stars"), recommended: count("recommended"))
        } catch BookingServiceIssue.missing { return PublicProgress() }
    }

    func rate(_ receipt: ConnectedBooking, stars: Int, feedback: String) async throws -> ConnectedBooking {
        guard let uid = account.identity?.userID, uid == receipt.playerUID, receipt.status == "completed" else {
            throw BookingServiceIssue.denied
        }
        let note = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...5).contains(stars), note.unicodeScalars.count <= 300 else {
            throw BookingServiceIssue.invalidInput("Choose 1–5 stars and keep feedback within 300 characters.")
        }
        let fields = ["rating": ["integerValue": String(stars)], "feedback": ["stringValue": note]]
        do {
            try await commit([["update": ["name": documentPrefix + "bookings/" + receipt.id, "fields": fields],
                               "updateMask": ["fieldPaths": Array(fields.keys)], "currentDocument": ["exists": true],
                               "updateTransforms": [["fieldPath": "ratedAt", "setToServerValue": "REQUEST_TIME"]]]])
        } catch {
            if let saved = try? await booking(id: receipt.id), saved.rating == stars, saved.feedback == note { return saved }
            throw error
        }
        return try await booking(id: receipt.id)
    }

    enum Action: String { case confirm = "confirmed", decline = "declined", cancel = "cancelled", complete = "completed" }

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
        if action == .cancel || action == .decline {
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
        var fields = ["slotID": ["stringValue": opening.id], "startEpoch": ["integerValue": String(start)],
                      "minutes": ["integerValue": String(opening.minutes)], "status": ["stringValue": status],
                      "previousStart": ["integerValue": String(expected.startEpoch)],
                      "previousMinutes": ["integerValue": String(expected.minutes)]]
        if let rate = expected.hourlyFils, let price = Self.quote(hourlyFils: rate, minutes: opening.minutes) {
            fields["priceFils"] = ["integerValue": String(price)]
        }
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
                                   slotID: String, startEpoch: Int, minutes: Int, focus: String, hourlyFils: Int?) -> [[String: Any]] {
        var bookingFields: [String: Any] = [
            "requestID": ["stringValue": requestID],
            "coachUID": ["stringValue": coachUID],
            "playerUID": ["stringValue": playerUID],
            "slotID": ["stringValue": slotID],
            "startEpoch": ["integerValue": String(startEpoch)],
            "minutes": ["integerValue": String(minutes)],
            "focus": ["stringValue": focus],
            "status": ["stringValue": "requested"]
        ]
        if let hourlyFils, let price = Self.quote(hourlyFils: hourlyFils, minutes: minutes) {
            bookingFields["hourlyFils"] = ["integerValue": String(hourlyFils)]
            bookingFields["priceFils"] = ["integerValue": String(price)]
        }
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
                                previousMinutes: doc.fields["previousMinutes"]?.integerValue.flatMap(Int.init),
                                hourlyFils: doc.fields["hourlyFils"]?.integerValue.flatMap(Int.init),
                                priceFils: doc.fields["priceFils"]?.integerValue.flatMap(Int.init),
                                rating: doc.fields["rating"]?.integerValue.flatMap(Int.init), feedback: doc.fields["feedback"]?.stringValue)
    }
}
