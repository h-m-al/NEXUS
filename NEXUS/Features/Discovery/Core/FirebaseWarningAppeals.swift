import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif

/// A second, private decision linked to one warning. This never overwrites
/// the reporter’s receipt or changes a ban, suspension or media decision.
nonisolated struct WarningAppeal: Identifiable, Equatable {
    enum Status: String, CaseIterable {
        case pending, upheld, withdrawn
        var label: String {
            switch self {
            case .pending: "Awaiting review"
            case .upheld: "Warning upheld"
            case .withdrawn: "Warning withdrawn"
            }
        }
    }
    let id: String
    let playerUID: String
    let message: String
    let statement: String
    let submitted: Date
    let status: Status
    let reply: String?
    let decided: Date?
    let version: String

    func canReview(original: ConnectedCase, as viewer: String) -> Bool {
        original.collection == .reports && original.id == id && original.status == "warned" &&
            original.reportedUID == playerUID && status == .pending &&
            !viewer.isEmpty && viewer != playerUID && viewer != original.owner &&
            original.reviewerUID != nil && viewer != original.reviewerUID
    }

    static func explanation(_ input: String) throws -> String {
        guard let text = SharingSafety.decisionReason(input) else {
            throw CaseServiceIssue.invalidInput("Write an explanation in 8–500 characters.")
        }
        try SharingSafety.check(text)
        return text
    }
}

/// Pilot limited to the local emulators. Both player and staff use their own
/// Firebase credentials. No client can assign a claim or reverse a sanction.
@MainActor
struct FirebaseWarningAppeals {
    let account: FirebaseIdentityService

    struct Page {
        let appeals: [WarningAppeal]
        let next: Cursor?
    }
    struct Cursor {
        fileprivate let reviewer: String
        fileprivate let date: String
        fileprivate let name: String
    }

    private var documents: String { account.configuration.databaseName + "/documents/" }
    private var prefix: String { documents + "warningAppeals/" }
    private var root: URL { account.configuration.firestoreURL }

    private func viewer(staff: Bool = false) throws -> String {
        guard account.configuration == .emulator else { throw CaseServiceIssue.denied }
        guard let identity = account.identity else { throw IdentityIssue.signInAgain }
        guard !staff || identity.isReviewer else { throw CaseServiceIssue.denied }
        return identity.userID
    }

    func lookup(id: String) async throws -> WarningAppeal? {
        let uid = try viewer()
        guard UUID(uuidString: id) != nil else { throw CaseServiceIssue.invalidResponse }
        let url = root.appendingPathComponent("warningAppeals/" + id)
        let data: Data
        do { data = try await send(URLRequest(url: url), viewer: uid) }
        catch CaseServiceIssue.missing { return nil }
        let row = try parse(JSONDecoder().decode(Document.self, from: data))
        guard row.id == id, row.playerUID == uid || account.identity?.isReviewer == true else {
            throw CaseServiceIssue.invalidResponse
        }
        return row
    }

    func submit(_ notice: FirebasePlayerWarnings.Notice, statement: String) async throws -> WarningAppeal {
        let uid = try viewer()
        guard UUID(uuidString: notice.id) != nil, notice.appealable, notice.acknowledgedAt != nil,
              notice.withdrawnAt == nil else { throw CaseServiceIssue.denied }
        let text = try WarningAppeal.explanation(statement)
        let values = fields(["playerUID": uid, "message": notice.message, "statement": text, "status": "pending"])
        let open: [String: Any] = ["update": ["name": prefix + notice.id, "fields": values],
            "currentDocument": ["exists": false], "updateTransforms": [stamp("createdAt")]]
        let flag = noticeStamp(player: uid, id: notice.id, key: "appealedAt")
        do { try await commit([open, flag], viewer: uid) }
        catch {
            // Reconcile only an identical request after a lost response.
            guard !Task.isCancelled, try viewer() == uid,
                  let existing = try? await lookup(id: notice.id), existing.playerUID == uid,
                  existing.message == notice.message, existing.statement == text else { throw error }
            return existing
        }
        guard let saved = try await lookup(id: notice.id), saved.playerUID == uid, saved.statement == text,
              saved.message == notice.message else { throw CaseServiceIssue.invalidResponse }
        return saved
    }

    func page(after token: Cursor? = nil) async throws -> Page {
        let uid = try viewer(staff: true)
        var query: [String: Any] = [
            "from": [["collectionId": "warningAppeals"]],
            "orderBy": ["createdAt", "__name__"].map { ["field": ["fieldPath": $0], "direction": "DESCENDING"] as [String: Any] },
            "limit": 21
        ]
        if let token {
            guard token.reviewer == uid else { throw CaseServiceIssue.denied }
            query["startAt"] = ["before": false, "values": [["timestampValue": token.date], ["referenceValue": token.name]]]
        }
        let data = try await post(":runQuery", body: ["structuredQuery": query], viewer: uid)
        struct Row: Decodable { let document: Document? }
        let rows = try JSONDecoder().decode([Row].self, from: data)
        let docs = rows.compactMap(\.document)
        guard try viewer(staff: true) == uid, !rows.isEmpty, rows.count <= 21,
              rows.count == docs.count || (rows.count == 1 && docs.isEmpty),
              Set(docs.map(\.name)).count == docs.count, !docs.contains(where: { $0.name == token?.name }) else {
            throw CaseServiceIssue.invalidResponse
        }
        let entries = try docs.map(parse)
        var next: Cursor?
        if docs.count == 21 {
            guard let timestamp = docs[19].fields["createdAt"]?.timestampValue else { throw CaseServiceIssue.invalidResponse }
            next = Cursor(reviewer: uid, date: timestamp, name: docs[19].name)
        }
        return Page(appeals: Array(entries.prefix(20)), next: next)
    }

    func decide(_ item: WarningAppeal, original: ConnectedCase, outcome: WarningAppeal.Status,
                explanation: String) async throws -> WarningAppeal {
        let uid = try viewer(staff: true)
        guard item.canReview(original: original, as: uid), UUID(uuidString: item.id) != nil,
              FirebaseIdentityService.validUID(item.playerUID), outcome != .pending else { throw CaseServiceIssue.denied }
        let note = try WarningAppeal.explanation(explanation)
        let name = prefix + item.id
        let write: [String: Any] = ["update": ["name": name, "fields": fields(["status": outcome.rawValue, "reply": note])],
            "updateMask": ["fieldPaths": ["status", "reply"]], "currentDocument": ["updateTime": item.version],
            "updateTransforms": [stamp("decidedAt")]]
        let audit: [String: Any] = ["update": ["name": name + "/audit/decision", "fields": fields(["by": uid])],
            "currentDocument": ["exists": false], "updateTransforms": [stamp("at")]]
        var writes = [write, audit]
        if outcome == .withdrawn {
            writes.append(noticeStamp(player: item.playerUID, id: item.id, key: "withdrawnAt"))
        }
        do { try await commit(writes, viewer: uid) }
        catch {
            guard !Task.isCancelled, try viewer(staff: true) == uid,
                  let row = try? await resolved(item, outcome, note: note, reviewer: uid) else { throw error }
            return row
        }
        return try await resolved(item, outcome, note: note, reviewer: uid)
    }

    private func resolved(_ item: WarningAppeal, _ outcome: WarningAppeal.Status,
                          note: String, reviewer: String) async throws -> WarningAppeal {
        guard let result = try await lookup(id: item.id), result.status == outcome, result.reply == note,
              result.playerUID == item.playerUID, result.statement == item.statement, result.message == item.message,
              result.submitted == item.submitted, result.version != item.version else { throw CaseServiceIssue.conflict }
        let url = root.appendingPathComponent("warningAppeals/" + item.id + "/audit/decision")
        let data = try await send(URLRequest(url: url), viewer: reviewer)
        let audit = try JSONDecoder().decode(Document.self, from: data)
        guard audit.name == prefix + item.id + "/audit/decision", audit.fields["by"]?.stringValue == reviewer,
              date(audit.fields["at"]?.timestampValue) == result.decided else { throw CaseServiceIssue.conflict }
        return result
    }

    private struct Document: Decodable {
        struct Field: Decodable { let stringValue: String?; let timestampValue: String? }
        let name: String
        let fields: [String: Field]
        let updateTime: String
    }

    private func parse(_ doc: Document) throws -> WarningAppeal {
        let id = String(doc.name.dropFirst(prefix.count))
        let fields = doc.fields
        let note = fields["reply"]?.stringValue
        let decided = date(fields["decidedAt"]?.timestampValue)
        guard doc.name == prefix + id, UUID(uuidString: id) != nil, !doc.updateTime.isEmpty,
              let uid = fields["playerUID"]?.stringValue, FirebaseIdentityService.validUID(uid),
              let message = fields["message"]?.stringValue, !message.isEmpty,
              let text = fields["statement"]?.stringValue, !text.isEmpty,
              let created = date(fields["createdAt"]?.timestampValue),
              let status = fields["status"]?.stringValue.flatMap(WarningAppeal.Status.init(rawValue:)),
              status == .pending ? fields["reply"] == nil && fields["decidedAt"] == nil
                                 : (note?.isEmpty == false && decided != nil)
        else { throw CaseServiceIssue.invalidResponse }
        return WarningAppeal(id: id, playerUID: uid, message: message, statement: text, submitted: created,
                             status: status, reply: note, decided: decided, version: doc.updateTime)
    }

    private func date(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw))
            ?? (try? Date.ISO8601FormatStyle().parse(raw))
    }

    private func fields(_ values: [String: String]) -> [String: Any] {
        values.mapValues { ["stringValue": $0] }
    }

    private func stamp(_ field: String) -> [String: String] {
        ["fieldPath": field, "setToServerValue": "REQUEST_TIME"]
    }

    private func noticeStamp(player: String, id: String, key: String) -> [String: Any] {
        ["transform": ["document": documents + "accountWarnings/" + player + "/notices/" + id,
                       "fieldTransforms": [stamp(key)]], "currentDocument": ["exists": true]]
    }

    private func commit(_ writes: [[String: Any]], viewer uid: String) async throws {
        _ = try await post(":commit", body: ["writes": writes], viewer: uid)
    }

    private func post(_ operation: String, body: [String: Any], viewer uid: String) async throws -> Data {
        guard let url = URL(string: root.absoluteString + operation) else { throw CaseServiceIssue.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await send(request, viewer: uid)
    }

    private func send(_ request: URLRequest, viewer uid: String) async throws -> Data {
        try Task.checkCancellation()
        guard try viewer() == uid else { throw IdentityIssue.signInAgain }
        let (data, status) = try await account.authorized(request)
        try Task.checkCancellation()
        guard try viewer() == uid else { throw IdentityIssue.signInAgain }
        switch status {
        case 200: return data
        case 401, 403: throw CaseServiceIssue.denied
        case 404: throw CaseServiceIssue.missing
        case 400, 409, 412: throw CaseServiceIssue.conflict
        default: throw CaseServiceIssue.unavailable
        }
    }
}
