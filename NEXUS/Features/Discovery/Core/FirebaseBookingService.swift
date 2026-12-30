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
        guard !trimmedSlot.isEmpty, trimmedSlot.unicodeScalars.count <= 128 else {
            throw BookingServiceIssue.invalidInput("Choose a valid coaching slot.")
        }
        guard !trimmedFocus.isEmpty, trimmedFocus.unicodeScalars.count <= 160 else {
            throw BookingServiceIssue.invalidInput("Describe your training goal in 1–160 characters.")
        }
        let seconds = start.timeIntervalSince1970
        guard [30, 45, 60].contains(minutes), seconds.isFinite, seconds > 0,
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
            throw issue
        }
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
        for index in 0..<(minutes / 15) {
            let bucket = startEpoch + index * 900
            let lockFields: [String: Any] = [
                "bookingID": ["stringValue": requestID],
                "coachUID": ["stringValue": coachUID],
                "playerUID": ["stringValue": playerUID],
                "startEpoch": ["integerValue": String(startEpoch)],
                "bucketEpoch": ["integerValue": String(bucket)]
            ]
            ops.append(createOp(path: "slotLocks/\(coachUID)__\(bucket)", fields: lockFields))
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
        let fields: [String: Field]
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
              let minText = doc.fields["minutes"]?.integerValue, let minutes = Int(minText),
              let focus = doc.fields["focus"]?.stringValue,
              let status = doc.fields["status"]?.stringValue,
              let createdAt = doc.fields["createdAt"]?.timestampValue else {
            throw BookingServiceIssue.invalidResponse
        }
        return ConnectedBooking(id: expectedID, coachUID: coachUID, playerUID: playerUID, slotID: slotID,
                                startEpoch: startEpoch, minutes: minutes, focus: focus, status: status, createdAt: createdAt)
    }
}
