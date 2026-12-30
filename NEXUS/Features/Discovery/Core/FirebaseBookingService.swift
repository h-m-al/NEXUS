import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif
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
    var declineReason: String? = nil
    var proposalReason: String? = nil
    var proposalState: String? = nil
    var proposedStart: Int? = nil
    var proposedMinutes: Int? = nil

    var hasProposal: Bool {
        proposalState == "pending" && ["requested", "confirmed"].contains(status) && previousStart == nil
    }

    func counterpart(for viewer: String) -> String? {
        guard playerUID != coachUID, !viewer.isEmpty, !playerUID.isEmpty, !coachUID.isEmpty else { return nil }
        if playerUID == viewer { return coachUID }
        return coachUID == viewer ? playerUID : nil
    }

    /// Use the booking reference when a person has no shared profile.
    /// These strings are presentation only. Messages and decisions use the
    /// authenticated counterpart and the exact booking revision.
    var shortReference: String? {
        UUID(uuidString: id).map { String($0.uuidString.prefix(6)) }
    }

    @MainActor
    func participantTitle(for viewer: String, listing: FirebaseBookingService.Coach? = nil,
                          player: (id: String, handle: String)? = nil) -> String? {
        guard let peer = counterpart(for: viewer) else { return nil }
        let reference = shortReference.map { " · Session " + $0 } ?? ""
        if peer == coachUID {
            if let listing, listing.id == peer {
                let name = listing.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty && name != peer { return "Coach · " + name }
            }
            return "Coach" + reference
        }
        if let player, player.id == peer, player.handle != peer,
           player.handle == player.handle.trimmingCharacters(in: .whitespacesAndNewlines),
           GamerCard(handle: player.handle).validHandle {
            return "Player · @" + player.handle
        }
        return "Player" + reference
    }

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

    /// A matching status alone is insufficient after a delayed response.
    /// A rescheduled appointment or a different pair requires a fresh review.
    func isSameSession(as old: Self) -> Bool {
        id == old.id && playerUID == old.playerUID && coachUID == old.coachUID &&
        slotID == old.slotID && startEpoch == old.startEpoch && minutes == old.minutes &&
        hourlyFils == old.hourlyFils && priceFils == old.priceFils && focus == old.focus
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
    case invalidInput(String), denied, rateChanged, sessionChanged, slotUnavailable, requestConflict, missing, unavailable, invalidResponse
    var errorDescription: String? {
        switch self {
        case .invalidInput(let message): message
        case .denied: "This account cannot perform that booking action."
        case .rateChanged: "The coaching offer changed. Review the current price and confirm again."
        case .sessionChanged: "This session changed. Refresh the calendar and review it before trying again."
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

    func reserve(requestID: UUID, coachUID: String, slotID: String, start: Date, minutes: Int, focus: String, hourlyFils: Int? = nil,
                 reviewing snapshot: OfferSnapshot? = nil) async throws -> BookingReservationOutcome {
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
        try SharingSafety.check(trimmedFocus)
        let seconds = start.timeIntervalSince1970
        guard [30, 45, 60].contains(minutes), seconds.isFinite, seconds > 0, seconds < Double(Int.max - 3600),
              seconds.truncatingRemainder(dividingBy: 900) == 0 else {
            throw BookingServiceIssue.invalidInput("Choose a 15-minute start time and a 30, 45 or 60 minute duration.")
        }
        guard let hourlyFils, let price = Self.quote(hourlyFils: hourlyFils, minutes: minutes) else {
            throw BookingServiceIssue.invalidInput("Choose a valid coaching offer.")
        }
        let startEpoch = Int(seconds)
        let id = requestID.uuidString
        func matches(_ saved: ConnectedBooking) -> Bool {
            saved.id == id && saved.playerUID == playerUID && saved.coachUID == coachUID && saved.slotID == trimmedSlot
                && saved.startEpoch == startEpoch && saved.minutes == minutes && saved.focus == trimmedFocus
                && saved.hourlyFils == hourlyFils && saved.priceFils == price
        }
        do {
            if let snapshot {
                guard snapshot.viewer == playerUID, snapshot.coach.id == coachUID,
                      snapshot.coach.hourlyFils == hourlyFils, snapshot.opening.id == trimmedSlot,
                      snapshot.opening.start == start, snapshot.opening.minutes == minutes else {
                    throw BookingServiceIssue.requestConflict
                }
                let listing = try await coach(id: coachUID)
                guard listing == snapshot.coach else { throw BookingServiceIssue.rateChanged }
                let offered = try await listedOpenings(coach: coachUID).first { $0.id == trimmedSlot }
                guard snapshot.isCurrent(listing: listing, opening: offered, now: Date()),
                      try await isFree(snapshot.opening, coach: coachUID, replacing: nil) else {
                    throw BookingServiceIssue.slotUnavailable
                }
            }
            try Task.checkCancellation()
            guard account.identity?.userID == playerUID else { throw IdentityIssue.signInAgain }
            // The opening precondition closes the race between the fresh read and the batch.
            // Rules recheck the current rate and atomic locks protect both calendars.
            let writes = reservationWrites(
                requestID: id, coachUID: coachUID, playerUID: playerUID,
                slotID: trimmedSlot, startEpoch: startEpoch, minutes: minutes, focus: trimmedFocus,
                hourlyFils: hourlyFils, revision: snapshot?.opening.version
            )
            try await commit(writes)
            let saved = try await booking(id: id)
            guard matches(saved), account.identity?.userID == playerUID else { throw BookingServiceIssue.requestConflict }
            return BookingReservationOutcome(booking: saved, replayed: false)
        } catch {
            guard account.identity?.userID == playerUID, !Task.isCancelled else { throw error }
            // A successful request may have lost its acknowledgement or be retried after prices changed.
            if let existing = try? await booking(id: id), existing.playerUID == playerUID {
                if matches(existing) { return BookingReservationOutcome(booking: existing, replayed: true) }
                throw BookingServiceIssue.requestConflict
            }
            if error as? BookingServiceIssue == .denied {
                if let listing = try? await coach(id: coachUID), listing.hourlyFils != hourlyFils {
                    throw BookingServiceIssue.rateChanged
                }
                if let available = try? await openings(coach: coachUID),
                   !available.contains(where: { $0.id == trimmedSlot && $0.minutes == minutes && $0.start == start }) {
                    throw BookingServiceIssue.slotUnavailable
                }
            }
            throw error
        }
    }

    struct OfferSnapshot {
        let viewer: String
        let coach: Coach
        let opening: Opening
        var total: Int? { coach.hourlyFils.flatMap { FirebaseBookingService.quote(hourlyFils: $0, minutes: opening.minutes) } }

        func isCurrent(listing: Coach, opening fresh: Opening?, now: Date) -> Bool {
            guard let fresh, !viewer.isEmpty, coach.id != viewer, !coach.id.isEmpty, !opening.id.isEmpty,
                  coach.version?.isEmpty == false, opening.version?.isEmpty == false, total != nil else { return false }
            return listing == coach && opening == fresh && fresh.version == opening.version && opening.start > now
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
        var opening: Opening? { didSet { if opening != oldValue || opening?.version != oldValue?.version { requestID = UUID() } } }
        var focus = "" { didSet { if focus != oldValue { requestID = UUID() } } }
        private(set) var requestID = UUID()

        var needsDiscard: Bool {
            opening != nil || !focus.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        enum Revision { case unchanged, changedTerms, unavailable }

        /// Keep an unfinished focus across a conversation or a calendar retry.
        /// The request may only resume with the original listing and slot revisions.
        mutating func revalidate(_ previous: Coach, latest: Coach, from fresh: [Opening], now: Date) -> Revision {
            guard latest == previous, latest.version?.isEmpty == false else {
                opening = nil
                return .changedTerms
            }
            guard let choice = opening else { return .unchanged }
            guard choice.start > now, choice.version?.isEmpty == false else {
                opening = nil
                return .unavailable
            }
            refresh(from: fresh)
            return opening == nil ? .unavailable : .unchanged
        }

        /// A time change starts a new request but keeps what the player wants to practise.
        mutating func refresh(from openings: [Opening]) {
            if let opening, !openings.contains(where: { $0 == opening && $0.version == opening.version }) { self.opening = nil }
        }
    }

    func coaches() async throws -> [Coach] {
        try await documents(collection: "coachDirectory", field: "published", value: ["booleanValue": true])
            .map(parseCoach).sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    private func parseCoach(_ doc: WireDocument) throws -> Coach {
        guard doc.name == documentPrefix + "coachDirectory/" + doc.id,
              FirebaseIdentityService.validUID(doc.id),
              let name = doc.fields["displayName"]?.stringValue, let game = doc.fields["game"]?.stringValue,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !game.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BookingServiceIssue.invalidResponse
        }
        let rate = doc.fields["hourlyFils"]?.integerValue.flatMap(Int.init)
        if let rate, Self.quote(hourlyFils: rate, minutes: 60) == nil { throw BookingServiceIssue.invalidResponse }
        return Coach(id: doc.id, name: name, game: game, headline: doc.fields["headline"]?.stringValue,
                     hourlyFils: rate, version: doc.updateTime)
    }

    func coach(id: String) async throws -> Coach {
        guard FirebaseIdentityService.validUID(id) else { throw BookingServiceIssue.invalidResponse }
        let data = try await send(URLRequest(url: configuration.firestoreURL.appendingPathComponent("coachDirectory/" + id)))
        let listing = try parseCoach(decode(WireDocument.self, data: data))
        guard listing.id == id else { throw BookingServiceIssue.invalidResponse }
        return listing
    }

    nonisolated static func quote(hourlyFils: Int, minutes: Int) -> Int? {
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
        try SharingSafety.check(text)
        guard let version = original.version, !version.isEmpty, (1...160).contains(text.unicodeScalars.count), !text.contains(where: \.isNewline),
              Self.quote(hourlyFils: hourlyFils, minutes: 60) != nil else {
            throw BookingServiceIssue.invalidInput("Enter one line describing your offer and a valid BD hourly rate.")
        }
        // Both a normal response and a lost acknowledgement must resolve to
        // this public offer. A later edit in another window is not a success.
        let conflict = BookingServiceIssue.invalidInput("This offer changed. Close it and refresh before editing again.")
        func matches(_ current: Coach) -> Bool {
            account.identity?.userID == actor.userID && account.identity?.isCoach == true &&
            current.id == actor.userID && current.version?.isEmpty == false &&
            current.name == original.name && current.game == original.game &&
            current.headline == text && current.hourlyFils == hourlyFils
        }
        do {
            try await commit([["update": ["name": documentPrefix + "coachDirectory/" + actor.userID,
                                          "fields": ["headline": ["stringValue": text], "hourlyFils": ["integerValue": String(hourlyFils)]]],
                               "updateMask": ["fieldPaths": ["headline", "hourlyFils"]], "currentDocument": ["updateTime": version]]])
        } catch {
            try Task.checkCancellation()
            guard account.identity?.userID == actor.userID else { throw IdentityIssue.signInAgain }
            if let latest = try? await coach(id: actor.userID) {
                if matches(latest) { return latest }
                if latest.version != version { throw conflict }
            }
            if error as? BookingServiceIssue == .slotUnavailable { throw conflict }
            throw error
        }
        let current = try await coach(id: actor.userID)
        guard matches(current) else { throw conflict }
        return current
    }

    func openings(coach: String, replacing booking: ConnectedBooking? = nil) async throws -> [Opening] {
        guard FirebaseIdentityService.validUID(coach) else { throw BookingServiceIssue.invalidResponse }
        if let booking {
            guard booking.coachUID == coach, let uid = account.identity?.userID,
                  uid == booking.playerUID || uid == booking.coachUID else { throw BookingServiceIssue.denied }
        }
        guard let viewer = account.identity?.userID else { throw IdentityIssue.signInAgain }
        let candidates = try await listedOpenings(coach: coach)
        // Each public marker needs a rules check for a covering published
        // opening. Keep cross-account reads small. Own time is owner-only.
        let limit = viewer == coach ? 8 : 2
        var available: [Opening] = []
        for offset in stride(from: 0, to: candidates.count, by: limit) {
            try Task.checkCancellation()
            guard account.identity?.userID == viewer else { throw IdentityIssue.signInAgain }
            let group = candidates[offset..<min(offset + limit, candidates.count)]
            let paths = try group.map { try markerPaths($0, coach: coach, viewer: viewer, replacing: booking) }
            let busy = try await occupied(Set(paths.flatMap { $0 }))
            guard account.identity?.userID == viewer else { throw IdentityIssue.signInAgain }
            for (opening, required) in zip(group, paths) where busy.isDisjoint(with: required) {
                available.append(opening)
            }
        }
        return available.filter { $0.start > Date() }
    }

    /// Check one visible directory row without scanning the occupied quarters of every opening.
    func nextOpening(coach: String) async throws -> Opening? {
        guard FirebaseIdentityService.validUID(coach) else { throw BookingServiceIssue.invalidResponse }
        for candidate in try await listedOpenings(coach: coach) {
            try Task.checkCancellation()
            if try await isFree(candidate, coach: coach, replacing: nil) { return candidate }
        }
        return nil
    }

    private func listedOpenings(coach: String) async throws -> [Opening] {
        try await documents(collection: "openings", parent: "coachDirectory/" + coach,
                                             field: "available", value: ["booleanValue": true]).map { doc in
            guard let raw = doc.fields["startEpoch"]?.integerValue, let start = Int(raw),
                  let length = doc.fields["minutes"]?.integerValue, let minutes = Int(length),
                  [30, 45, 60].contains(minutes), start > 0, start <= 999_999_999_999, start % 900 == 0,
                  doc.id == String(start), doc.name == documentPrefix + "coachDirectory/" + coach + "/openings/" + raw else { throw BookingServiceIssue.invalidResponse }
            return Opening(id: doc.id, start: Date(timeIntervalSince1970: Double(start)), minutes: minutes, version: doc.updateTime)
        }.filter { $0.start > Date() }.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }

    private func isFree(_ opening: Opening, coach: String, replacing booking: ConnectedBooking?) async throws -> Bool {
        guard let viewer = account.identity?.userID else { throw IdentityIssue.signInAgain }
        let paths = try markerPaths(opening, coach: coach, viewer: viewer, replacing: booking)
        let busy = try await occupied(paths)
        guard account.identity?.userID == viewer else { throw IdentityIssue.signInAgain }
        return busy.isEmpty
    }

    private func markerPaths(_ opening: Opening, coach: String, viewer: String, replacing booking: ConnectedBooking?) throws -> Set<String> {
        guard let start = Int(exactly: opening.start.timeIntervalSince1970), start > 0, start <= 999_999_999_999,
              start % 900 == 0, [30, 45, 60].contains(opening.minutes) else { throw BookingServiceIssue.invalidResponse }
        var quarters = Self.quarters(start: start, minutes: opening.minutes)
        if let booking {
            guard booking.coachUID == coach, booking.counterpart(for: viewer) != nil,
                  booking.startEpoch > 0, booking.startEpoch <= 999_999_999_999,
                  [30,45,60].contains(booking.minutes) else { throw BookingServiceIssue.denied }
            quarters.subtract(Self.quarters(start: booking.startEpoch, minutes: booking.minutes))
        }
        // A coach never probes a player's private schedule. The player checks
        // both calendars when accepting. The commit must still acquire locks.
        var paths = Set<String>()
        for uid in Set([coach, viewer]) {
            for epoch in quarters { paths.insert(documentPrefix + "coachDirectory/\(uid)/occupied/\(epoch)") }
        }
        return paths
    }

    private func occupied(_ paths: Set<String>) async throws -> Set<String> {
        guard !paths.isEmpty else { return [] }
        try Task.checkCancellation()
        var request = URLRequest(url: URL(string: configuration.firestoreURL.absoluteString + ":batchGet")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["documents": paths.sorted()])
        struct Row: Decodable {
            struct Marker: Decodable { let name: String }
            let found: Marker?
            let missing: String?
        }
        let rows = try decode([Row].self, data: await send(request))
        try Task.checkCancellation()
        var expected = paths
        var busy = Set<String>()
        for row in rows {
            guard (row.found == nil) != (row.missing == nil),
                  let key = row.found?.name ?? row.missing,
                  expected.remove(key) != nil else { throw BookingServiceIssue.invalidResponse }
            if row.found != nil { busy.insert(key) }
        }
        guard expected.isEmpty else { throw BookingServiceIssue.invalidResponse }
        return busy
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
        guard let coach = account.identity, coach.isCoach, FirebaseIdentityService.validUID(opening.id),
              let version = opening.version, !version.isEmpty else { throw BookingServiceIssue.denied }
        try await commit([["delete": documentPrefix + "coachDirectory/\(coach.userID)/openings/\(opening.id)",
                           "currentDocument": ["updateTime": version]]])
    }

    func sessions(asCoach: Bool) async throws -> [ConnectedBooking] {
        guard let actor = account.identity, !asCoach || actor.isCoach else { throw BookingServiceIssue.denied }
        let docs = try await documents(collection: "bookings", field: asCoach ? "coachUID" : "playerUID",
                                       value: ["stringValue": actor.userID])
        guard account.identity?.userID == actor.userID else { throw IdentityIssue.signInAgain }
        return try docs.map { doc in
            let item = try parse(doc, expectedID: doc.id)
            guard (asCoach ? item.coachUID : item.playerUID) == actor.userID else { throw BookingServiceIssue.denied }
            return item
        }.sorted { ($0.startEpoch, $0.id) < ($1.startEpoch, $1.id) }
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

    /// Ignore hidden seconds in a minute-precision picker, then round up to a quarter.
    nonisolated static func publicationStart(_ selection: Date) -> Date {
        let minutes = floor(selection.timeIntervalSince1970 / 60)
        return Date(timeIntervalSince1970: ceil(minutes / 15) * 900)
    }

    private func checkActor(_ uid: String, after error: Error) throws {
        try Task.checkCancellation()
        if error is CancellationError { throw error }
        guard account.identity?.userID == uid else { throw IdentityIssue.signInAgain }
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
            try checkActor(uid, after: error)
            let saved = try await booking(id: receipt.id)
            if saved.isSameSession(as: receipt), saved.rating == stars, saved.feedback == note { return saved }
            throw error
        }
        return try await booking(id: receipt.id)
    }

    /// Offering another window is a versioned change to this private receipt.
    /// A suggestion never reserves a second time on either calendar.
    func propose(_ booking: ConnectedBooking, opening: Opening, reason: String) async throws -> ConnectedBooking {
        guard let actor = account.identity, actor.isCoach, actor.userID == booking.coachUID else {
            throw BookingServiceIssue.denied
        }
        let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        try SharingSafety.check(text)
        guard SharingSafety.decisionReason(text, limit: 300) != nil else {
            throw BookingServiceIssue.invalidInput("Tell your player why you’re suggesting a change in 8–300 characters.")
        }
        guard !booking.hasProposal, booking.previousStart == nil, booking.start > .now,
              ["requested", "confirmed"].contains(booking.status), opening.start > .now,
              let start = Int(opening.id), start != booking.startEpoch, start % 900 == 0,
              Double(start) == opening.start.timeIntervalSince1970, [30, 45, 60].contains(opening.minutes)
        else { throw BookingServiceIssue.invalidInput("Choose a different future opening.") }
        guard try await isFree(opening, coach: actor.userID, replacing: booking) else { throw BookingServiceIssue.slotUnavailable }
        return try await updateProposal(booking, state: "pending", opening: opening, reason: text)
    }

    func dismissProposal(_ booking: ConnectedBooking) async throws -> ConnectedBooking {
        guard let actor = account.identity, booking.hasProposal,
              actor.userID == booking.playerUID || (actor.isCoach && actor.userID == booking.coachUID)
        else { throw BookingServiceIssue.denied }
        return try await updateProposal(booking, state: actor.userID == booking.coachUID ? "withdrawn" : "declined")
    }

    func acceptProposal(_ booking: ConnectedBooking) async throws -> ConnectedBooking {
        guard booking.playerUID == account.identity?.userID, let opening = booking.proposal else { throw BookingServiceIssue.denied }
        return try await reschedule(booking, to: opening)
    }

    private func updateProposal(_ booking: ConnectedBooking, state: String, opening: Opening? = nil, reason: String? = nil) async throws -> ConnectedBooking {
        guard let version = booking.version, UUID(uuidString: booking.id) != nil else { throw BookingServiceIssue.invalidResponse }
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        var fields = ["proposalState": ["stringValue": state]]
        if let opening, let reason {
            fields["proposalReason"] = ["stringValue": reason]
            fields["proposedStart"] = ["integerValue": opening.id]
            fields["proposedMinutes"] = ["integerValue": String(opening.minutes)]
        }
        var write: [String: Any] = [
            "update": ["name": documentPrefix + "bookings/" + booking.id, "fields": fields],
            "updateMask": ["fieldPaths": Array(fields.keys)], "currentDocument": ["updateTime": version]
        ]
        if opening != nil { write["updateTransforms"] = [["fieldPath": "proposedAt", "setToServerValue": "REQUEST_TIME"]] }
        func matches(_ saved: ConnectedBooking) -> Bool {
            guard saved.version != nil, saved.version != version, saved.isSameSession(as: booking),
                  saved.status == booking.status, saved.proposalState == state else { return false }
            if let opening { return saved.proposal == opening && saved.proposalReason == reason }
            return saved.proposedStart == booking.proposedStart && saved.proposedMinutes == booking.proposedMinutes &&
                saved.proposalReason == booking.proposalReason
        }
        do { try await commit([write]) }
        catch {
            try checkActor(uid, after: error)
            let saved = try await self.booking(id: booking.id)
            guard let revision = saved.version, !revision.isEmpty else { throw BookingServiceIssue.invalidResponse }
            if matches(saved) { return saved }
            if revision != version { throw BookingServiceIssue.sessionChanged }
            throw error
        }
        let saved = try await self.booking(id: booking.id)
        guard matches(saved) else { throw BookingServiceIssue.sessionChanged }
        return saved
    }

    // The calendar editor checks fresh openings plus the coach's actual busy
    // quarters. Atomic participant locks are still required at booking time.
    func saveAvailability(replacing original: Opening?, start: Date, minutes: Int) async throws {
        guard let coach = account.identity, coach.isCoach else { throw BookingServiceIssue.denied }
        _ = try openingWrite(start: start, minutes: minutes)
        let candidate = Opening(id: String(Int(start.timeIntervalSince1970)), start: start, minutes: minutes)
        let all = try await listedOpenings(coach: coach.userID)
        let end = start.addingTimeInterval(TimeInterval(minutes * 60))
        guard !all.contains(where: {
            $0.id != original?.id && $0.start < end && start < $0.start.addingTimeInterval(TimeInterval($0.minutes * 60))
        }), try await isFree(candidate, coach: coach.userID, replacing: nil) else {
            throw BookingServiceIssue.invalidInput("That time overlaps an opening or a booking. Choose a free time.")
        }
        if let original { try await editOpening(original, start: start, minutes: minutes) }
        else { try await publish(start: start, minutes: minutes) }
    }

    enum Action: String { case confirm = "confirmed", decline = "declined", cancel = "cancelled", complete = "completed" }

    func change(_ booking: ConnectedBooking, to action: Action, reason: String = "") async throws -> ConnectedBooking {
        guard let actor = account.identity, actor.userID == booking.playerUID || actor.userID == booking.coachUID,
              action == .cancel || (actor.isCoach && actor.userID == booking.coachUID) else {
            throw BookingServiceIssue.denied
        }
        guard let version = booking.version, !version.isEmpty, UUID(uuidString: booking.id) != nil,
              booking.counterpart(for: actor.userID) != nil else { throw BookingServiceIssue.invalidResponse }
        guard !booking.hasProposal || action == .cancel || action == .complete else {
            throw BookingServiceIssue.invalidInput("Wait for a decision or withdraw your proposed time first.")
        }
        let clean = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        var fields = ["status": ["stringValue": action.rawValue]]
        if action == .decline {
            try SharingSafety.check(clean)
            guard SharingSafety.decisionReason(clean, limit: 300) != nil else {
                throw BookingServiceIssue.invalidInput("Give a reason in 8–300 characters.")
            }
            fields["declineReason"] = ["stringValue": clean]
        }
        var writes: [[String: Any]] = [[
            "update": ["name": documentPrefix + "bookings/" + booking.id, "fields": fields],
            "updateMask": ["fieldPaths": Array(fields.keys)], "currentDocument": ["updateTime": version],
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
        func matches(_ saved: ConnectedBooking) -> Bool {
            account.identity?.userID == actor.userID && saved.version != nil && saved.version != version &&
            saved.isSameSession(as: booking) && saved.status == action.rawValue &&
            (action != .decline || saved.declineReason == clean)
        }
        do { try await commit(writes) }
        catch {
            try checkActor(actor.userID, after: error)
            // A denied stale batch is different from a refused action on an unchanged receipt.
            // If the confirmation read itself fails, surface that failure for a safe refresh.
            let saved = try await self.booking(id: booking.id)
            guard let revision = saved.version, !revision.isEmpty else { throw BookingServiceIssue.invalidResponse }
            if matches(saved) { return saved }
            if revision != version { throw BookingServiceIssue.sessionChanged }
            throw error
        }
        let saved = try await self.booking(id: booking.id)
        guard matches(saved) else { throw BookingServiceIssue.sessionChanged }
        return saved
    }

    /// Holding the replacement and changing the shared receipt is atomic. Releasing the former
    /// quarters is a second idempotent commit so even a full hour fits the rules' read budget.
    func reschedule(_ expected: ConnectedBooking, to opening: Opening) async throws -> ConnectedBooking {
        let saved = try await holdReschedule(expected, to: opening)
        guard saved.previousStart != nil else { return saved }
        return try await releasePreviousTime(saved, allowPending: true)
    }

    func holdReschedule(_ expected: ConnectedBooking, to opening: Opening) async throws -> ConnectedBooking {
        guard let actor = account.identity else { throw IdentityIssue.signInAgain }
        guard actor.userID == expected.playerUID, !expected.hasProposal || expected.proposal == opening else {
            throw BookingServiceIssue.denied
        }
        guard let version = expected.version, expected.previousStart == nil,
              ["requested", "confirmed"].contains(expected.status), expected.start > .now,
              opening.start > .now, [30, 45, 60].contains(opening.minutes),
              let start = Int(opening.id), start > 0, start < Int.max - 3600, start % 900 == 0,
              Double(start) == opening.start.timeIntervalSince1970, start != expected.startEpoch else {
            throw BookingServiceIssue.invalidInput("Choose a different future opening for this session.")
        }
        let status = expected.hasProposal ? "confirmed" : "requested"
        var fields = ["slotID": ["stringValue": opening.id], "startEpoch": ["integerValue": String(start)],
                      "minutes": ["integerValue": String(opening.minutes)], "status": ["stringValue": status],
                      "previousStart": ["integerValue": String(expected.startEpoch)],
                      "previousMinutes": ["integerValue": String(expected.minutes)]]
        if expected.hasProposal { fields["proposalState"] = ["stringValue": "accepted"] }
        if let rate = expected.hourlyFils, let price = Self.quote(hourlyFils: rate, minutes: opening.minutes) {
            fields["priceFils"] = ["integerValue": String(price)]
        }
        var writes: [[String: Any]] = [["update": ["name": documentPrefix + "bookings/" + expected.id, "fields": fields],
                                        "updateMask": ["fieldPaths": Array(fields.keys)],
                                        "currentDocument": ["updateTime": version],
                                        "updateTransforms": [["fieldPath": "movedAt", "setToServerValue": "REQUEST_TIME"]]],
                                       markOpening(coach: expected.coachUID, slot: opening.id, available: false, revision: opening.version)]
        let old = Self.quarters(start: expected.startEpoch, minutes: expected.minutes)
        let new = Self.quarters(start: start, minutes: opening.minutes)
        writes += holdQuarters(id: expected.id, coachUID: expected.coachUID, playerUID: expected.playerUID,
                               startEpoch: start, quarters: new.subtracting(old))
        var writeFailure: Error?
        do { try await commit(writes) }
        catch {
            try checkActor(actor.userID, after: error)
            writeFailure = error
        }
        let saved = try await booking(id: expected.id)
        guard let revision = saved.version, !revision.isEmpty else { throw BookingServiceIssue.invalidResponse }
        if revision == version, let writeFailure {
            if let issue = writeFailure as? BookingServiceIssue, issue == .denied || issue == .slotUnavailable {
                throw BookingServiceIssue.slotUnavailable
            }
            throw writeFailure
        }
        let correctHold = saved.previousStart == expected.startEpoch && saved.previousMinutes == expected.minutes
        let released = saved.previousStart == nil && saved.previousMinutes == nil
        guard revision != version, saved.playerUID == expected.playerUID, saved.coachUID == expected.coachUID,
              saved.slotID == opening.id, saved.startEpoch == start, saved.minutes == opening.minutes,
              saved.focus == expected.focus, saved.hourlyFils == expected.hourlyFils,
              saved.priceFils == expected.hourlyFils.flatMap({ Self.quote(hourlyFils: $0, minutes: opening.minutes) }),
              correctHold || released, saved.status == status,
              !expected.hasProposal || saved.proposalState == "accepted" else {
            throw BookingServiceIssue.invalidInput("This session changed. Refresh it before choosing another time.")
        }
        return saved
    }

    func finishReschedule(_ booking: ConnectedBooking) async throws -> ConnectedBooking {
        try await releasePreviousTime(booking, allowPending: false)
    }

    private func releasePreviousTime(_ booking: ConnectedBooking, allowPending: Bool) async throws -> ConnectedBooking {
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
        var writeFailure: Error?
        do { try await commit(writes) }
        catch {
            try checkActor(uid, after: error)
            writeFailure = error
        }
        let saved = try await self.booking(id: booking.id)
        guard let revision = saved.version, !revision.isEmpty else { throw BookingServiceIssue.invalidResponse }
        if revision == version, let writeFailure {
            // Only the exact held receipt may offer the recoverable "finish releasing" action.
            if allowPending, saved == booking { return saved }
            throw writeFailure
        }
        guard revision != version, saved.isSameSession(as: booking), saved.status == booking.status,
              saved.previousStart == nil, saved.previousMinutes == nil else { throw BookingServiceIssue.sessionChanged }
        return saved
    }

    private func markOpening(coach: String, slot: String, available: Bool, revision: String? = nil) -> [String: Any] {
        let condition: [String: Any] = revision.map { ["updateTime": $0] } ?? ["exists": true]
        return ["update": ["name": documentPrefix + "coachDirectory/\(coach)/openings/\(slot)",
                    "fields": ["available": ["booleanValue": available]]],
         "updateMask": ["fieldPaths": ["available"]], "currentDocument": condition]
    }

    private func documents(collection: String, parent: String = "", field: String, value: [String: Any]) async throws -> [WireDocument] {
        let base = parent.isEmpty ? configuration.firestoreURL : configuration.firestoreURL.appendingPathComponent(parent)
        guard let url = URL(string: base.absoluteString + ":runQuery") else { throw BookingServiceIssue.invalidResponse }
        struct Row: Decodable { let document: WireDocument? }
        var result: [WireDocument] = []
        var cursor: String?
        var names = Set<String>()
        repeat {
            try Task.checkCancellation()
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
            guard page.count <= 50, page.allSatisfy({ names.insert($0.name).inserted }) else { throw BookingServiceIssue.invalidResponse }
            result.append(contentsOf: page)
            cursor = page.count == 50 ? page.last?.name : nil
        } while cursor != nil
        return result
    }

    func booking(id: String) async throws -> ConnectedBooking {
        guard FirebaseIdentityService.validUID(id) else { throw BookingServiceIssue.invalidInput("Enter a valid booking ID.") }
        let url = configuration.firestoreURL.appendingPathComponent("bookings").appendingPathComponent(id)
        let data = try await send(URLRequest(url: url))
        let receipt = try parse(decode(WireDocument.self, data: data), expectedID: id)
        guard let user = account.identity?.userID, receipt.counterpart(for: user) != nil else {
            throw BookingServiceIssue.denied
        }
        return receipt
    }

    private func reservationWrites(requestID: String, coachUID: String, playerUID: String,
                                   slotID: String, startEpoch: Int, minutes: Int, focus: String, hourlyFils: Int?, revision: String?) -> [[String: Any]] {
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
        ops.append(markOpening(coach: coachUID, slot: slotID, available: false, revision: revision))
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
        guard doc.name == prefix + expectedID, FirebaseIdentityService.validUID(expectedID),
              let coachUID = doc.fields["coachUID"]?.stringValue,
              let playerUID = doc.fields["playerUID"]?.stringValue,
              coachUID != playerUID, FirebaseIdentityService.validUID(coachUID), FirebaseIdentityService.validUID(playerUID),
              let slotID = doc.fields["slotID"]?.stringValue,
              let startText = doc.fields["startEpoch"]?.integerValue, let startEpoch = Int(startText),
              startEpoch > 0, startEpoch <= 999_999_999_999, startEpoch % 900 == 0,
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
                                rating: doc.fields["rating"]?.integerValue.flatMap(Int.init), feedback: doc.fields["feedback"]?.stringValue,
                                declineReason: doc.fields["declineReason"]?.stringValue,
                                proposalReason: doc.fields["proposalReason"]?.stringValue,
                                proposalState: doc.fields["proposalState"]?.stringValue,
                                proposedStart: doc.fields["proposedStart"]?.integerValue.flatMap(Int.init),
                                proposedMinutes: doc.fields["proposedMinutes"]?.integerValue.flatMap(Int.init))
    }
}

extension ConnectedBooking {
    @MainActor var proposal: FirebaseBookingService.Opening? {
        guard hasProposal, let epoch = proposedStart, let duration = proposedMinutes,
              [30, 45, 60].contains(duration) else { return nil }
        return .init(id: String(epoch), start: Date(timeIntervalSince1970: Double(epoch)), minutes: duration)
    }
}
