import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

nonisolated enum CaseCollection: String, CaseIterable, Identifiable, Sendable {
    case reports = "moderationReports", applications = "coachApplications"
    var id: Self { self }
    var title: String { self == .reports ? "Reports" : "Coach applications" }
    var ownerField: String { self == .reports ? "reporterUID" : "applicantUID" }
    var statuses: [ReviewStatus] { self == .reports ? [.pending, .actioned, .dismissed] : [.pending, .approved, .rejected] }
    var decisions: [String] { statuses.filter { $0 != .pending }.map(\.rawValue) }
}

nonisolated enum ReviewStatus: String, Identifiable, Sendable {
    case pending, actioned, dismissed, approved, rejected
    var id: Self { self }
    var label: String { self == .actioned ? "Action taken" : rawValue.capitalized }
    var timeField: String { self == .pending ? "createdAt" : "reviewedAt" }
    var direction: String { self == .pending ? "ASCENDING" : "DESCENDING" }
}

nonisolated struct ConnectedCase: Identifiable, Equatable, Sendable {
    let id: String
    let collection: CaseCollection
    let owner: String
    let subject: String
    let detail: String
    let evidence: String
    let status: String
    let reviewNote: String?
    let version: String
    var submittedAt: Date? = nil
    var reviewedAt: Date? = nil
    var reviewerUID: String? = nil
}

nonisolated enum CaseServiceIssue: LocalizedError, Equatable {
    case invalidInput(String), denied, conflict, missing, unavailable, invalidResponse, queueUnavailable
    var errorDescription: String? {
        switch self {
        case .invalidInput(let message): message
        case .denied: "This account does not have permission for that action."
        case .conflict: "The record already exists or another reviewer updated it. Refresh to see its current state."
        case .missing: "No record was found."
        case .queueUnavailable: "This queue is not ready. Ask the project owner to check the Firestore indexes."
        case .unavailable: "The database is unavailable. Check the connection and retry."
        case .invalidResponse: "The database returned an unexpected record. Refresh or contact the project owner."
        }
    }
}

@MainActor
struct FirebaseCaseService {
    let account: FirebaseIdentityService
    private var configuration: FirebaseConfiguration { account.configuration }
    private var documentPrefix: String { configuration.databaseName + "/documents/" }

    func submitReport(id: UUID, subject: String, reason: String, evidence: String) async throws {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        let fields = try ["reporterUID": uid, "subjectID": clean(subject, limit: 180, title: "Item identifier"),
                          "reason": clean(reason, limit: 300, title: "Reason"),
                          "evidence": clean(evidence, limit: 4096, title: "Evidence"), "status": "pending"]
        try await create(.reports, id: id.uuidString, fields: fields)
    }

    func apply(displayName: String, game: String, statement: String) async throws {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        let fields = try ["applicantUID": uid, "displayName": clean(displayName, limit: 100, title: "Display name"),
                          "game": clean(game, limit: 100, title: "Game"),
                          "statement": clean(statement, limit: 1000, title: "Coaching statement"), "status": "pending"]
        try await create(.applications, id: uid, fields: fields)
    }

    func record(_ collection: CaseCollection, id: String) async throws -> ConnectedCase {
        guard FirebaseIdentityService.validUID(id) else { throw CaseServiceIssue.invalidInput("Enter a valid record ID.") }
        let url = configuration.firestoreURL.appendingPathComponent(collection.rawValue).appendingPathComponent(id)
        let data = try await send(URLRequest(url: url))
        let document = try decode(WireDocument.self, data: data)
        let record = try parse(document, collection: collection)
        guard record.id == id else { throw CaseServiceIssue.invalidResponse }
        return record
    }

    struct Page {
        let records: [ConnectedCase]
        let next: String?
    }

    func queue(_ collection: CaseCollection, after cursor: String? = nil) async throws -> Page {
        guard account.identity?.isReviewer == true else { throw CaseServiceIssue.denied }
        let url = configuration.firestoreURL.appendingPathComponent(collection.rawValue)
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw CaseServiceIssue.invalidResponse }
        var items = [URLQueryItem(name: "pageSize", value: "30"), URLQueryItem(name: "orderBy", value: "createdAt desc")]
        if let cursor { items.append(URLQueryItem(name: "pageToken", value: cursor)) }
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let pageURL = components.url else { throw CaseServiceIssue.invalidResponse }
        let data = try await send(URLRequest(url: pageURL))
        struct Reply: Decodable { let documents: [WireDocument]?; let nextPageToken: String? }
        let reply = try decode(Reply.self, data: data)
        return try Page(records: (reply.documents ?? []).map { try parse($0, collection: collection) },
                        next: reply.nextPageToken.flatMap { $0.isEmpty ? nil : $0 })
    }

    struct ReviewCursor: Equatable {
        let collection: CaseCollection
        let status: ReviewStatus
        let timestamp: String
        let documentID: String
    }

    struct ReviewPage {
        let records: [ConnectedCase]
        let next: ReviewCursor?
    }

    /// Request one extra document to know whether another page exists, without counting the collection.
    func reviewQueue(_ collection: CaseCollection, status: ReviewStatus, after cursor: ReviewCursor? = nil,
                     pageSize: Int = 25) async throws -> ReviewPage {
        guard account.identity?.isReviewer == true else { throw CaseServiceIssue.denied }
        guard collection.statuses.contains(status), (1...25).contains(pageSize) else {
            throw CaseServiceIssue.invalidInput("Invalid queue filter or page size.")
        }
        let order = [status.timeField, "__name__"].map { ["field": ["fieldPath": $0], "direction": status.direction] as [String: Any] }
        var query: [String: Any] = [
            "from": [["collectionId": collection.rawValue]],
            "where": ["fieldFilter": ["field": ["fieldPath": "status"], "op": "EQUAL", "value": ["stringValue": status.rawValue]]],
            "orderBy": order, "limit": pageSize + 1
        ]
        if let cursor {
            guard cursor.collection == collection, cursor.status == status, FirebaseIdentityService.validUID(cursor.documentID),
                  Self.timestamp(cursor.timestamp) != nil else { throw CaseServiceIssue.invalidInput("Refresh this queue to continue.") }
            let reference = documentPrefix + collection.rawValue + "/" + cursor.documentID
            query["startAt"] = ["before": false, "values": [["timestampValue": cursor.timestamp], ["referenceValue": reference]]]
        }
        let url = URL(string: configuration.firestoreURL.absoluteString + ":runQuery")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["structuredQuery": query])
        struct Row: Decodable { let document: WireDocument? }
        let data = try await send(request, querying: true)
        let documents = try decode([Row].self, data: data).compactMap(\.document)
        guard documents.count <= pageSize + 1 else { throw CaseServiceIssue.invalidResponse }
        let records = try documents.map { document in
            let record = try parse(document, collection: collection)
            guard record.status == status.rawValue, Self.timestamp(document.fields[status.timeField]?.timestampValue) != nil
            else { throw CaseServiceIssue.invalidResponse }
            return record
        }
        guard records.count > pageSize else { return ReviewPage(records: records, next: nil) }
        let index = pageSize - 1
        guard let time = documents[index].fields[status.timeField]?.timestampValue else { throw CaseServiceIssue.invalidResponse }
        return ReviewPage(records: Array(records.prefix(pageSize)), next: ReviewCursor(
            collection: collection, status: status, timestamp: time, documentID: records[index].id))
    }

    private static func timestamp(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw))
            ?? (try? Date.ISO8601FormatStyle().parse(raw))
    }

    func review(_ item: ConnectedCase, decision: String, note: String) async throws {
        guard let identity = account.identity else { throw IdentityIssue.signInAgain }
        guard identity.isReviewer, item.owner != identity.userID else { throw CaseServiceIssue.denied }
        guard item.status == "pending", item.collection.decisions.contains(decision) else { throw CaseServiceIssue.conflict }
        let fields = try ["status": decision, "reviewedBy": identity.userID, "reviewNote": clean(note, limit: 500, title: "Review note")]
        var write = makeWrite(item.collection, id: item.id, fields: fields, timestamp: "reviewedAt")
        write["updateMask"] = ["fieldPaths": Array(fields.keys).sorted()]
        write["currentDocument"] = ["updateTime": item.version]
        try await commit(write)
    }

    private func clean(_ input: String, limit: Int, title: String) throws -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.unicodeScalars.count <= limit else {
            throw CaseServiceIssue.invalidInput("\(title) must contain 1–\(limit) characters.")
        }
        return text
    }

    private func create(_ collection: CaseCollection, id: String, fields: [String: String]) async throws {
        var write = makeWrite(collection, id: id, fields: fields, timestamp: "createdAt")
        write["currentDocument"] = ["exists": false]
        do { try await commit(write) }
        catch let issue as CaseServiceIssue where issue == .conflict || issue == .denied {
            // A connection can fail after the server has committed a write. Reusing the same ID is safe.
            if let existing = try? await record(collection, id: id), existing.owner == account.identity?.userID {
                let original = collection == .reports
                    ? [fields["subjectID"], fields["reason"], fields["evidence"]]
                    : [fields["displayName"], fields["game"], fields["statement"]]
                if original == [existing.subject, existing.detail, existing.evidence] { return }
                throw CaseServiceIssue.conflict
            }
            throw issue
        }
    }

    private func makeWrite(_ collection: CaseCollection, id: String, fields: [String: String], timestamp: String) -> [String: Any] {
        ["update": ["name": documentPrefix + collection.rawValue + "/" + id,
                    "fields": fields.mapValues { ["stringValue": $0] }],
         "updateTransforms": [["fieldPath": timestamp, "setToServerValue": "REQUEST_TIME"]]]
    }

    private func commit(_ write: [String: Any]) async throws {
        let url = URL(string: configuration.firestoreURL.absoluteString + ":commit")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["writes": [write]])
        let data = try await send(request)
        struct Reply: Decodable { let commitTime: String }
        guard try !decode(Reply.self, data: data).commitTime.isEmpty else { throw CaseServiceIssue.invalidResponse }
    }

    private func send(_ request: URLRequest, querying: Bool = false) async throws -> Data {
        let (data, status) = try await account.authorized(request)
        if (200..<300).contains(status) { return data }
        struct Failure: Decodable { struct Detail: Decodable { let status: String }; let error: Detail }
        let code = (try? JSONDecoder().decode(Failure.self, from: data))?.error.status
        if querying && code == "FAILED_PRECONDITION" { throw CaseServiceIssue.queueUnavailable }
        if status == 409 || ["ALREADY_EXISTS","FAILED_PRECONDITION","ABORTED"].contains(code) { throw CaseServiceIssue.conflict }
        if status == 403 { throw CaseServiceIssue.denied }
        if status == 404 { throw CaseServiceIssue.missing }
        if status == 400 { throw CaseServiceIssue.invalidResponse }
        throw CaseServiceIssue.unavailable
    }

    private struct WireDocument: Decodable {
        struct Field: Decodable { let stringValue: String?; let timestampValue: String? }
        let name: String
        let fields: [String: Field]
        let updateTime: String
    }

    private func decode<T: Decodable>(_ type: T.Type, data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw CaseServiceIssue.invalidResponse }
    }

    private func parse(_ doc: WireDocument, collection: CaseCollection) throws -> ConnectedCase {
        let prefix = documentPrefix + collection.rawValue + "/"
        guard doc.name.hasPrefix(prefix), !doc.updateTime.isEmpty else { throw CaseServiceIssue.invalidResponse }
        let id = String(doc.name.dropFirst(prefix.count))
        let isReport = collection == .reports
        guard FirebaseIdentityService.validUID(id),
              let owner = doc.fields[collection.ownerField]?.stringValue,
              let subject = doc.fields[isReport ? "subjectID" : "displayName"]?.stringValue,
              let detail = doc.fields[isReport ? "reason" : "game"]?.stringValue,
              let evidence = doc.fields[isReport ? "evidence" : "statement"]?.stringValue,
              let status = doc.fields["status"]?.stringValue, status == "pending" || collection.decisions.contains(status)
        else { throw CaseServiceIssue.invalidResponse }
        return ConnectedCase(id: id, collection: collection, owner: owner, subject: subject, detail: detail,
                             evidence: evidence, status: status, reviewNote: doc.fields["reviewNote"]?.stringValue, version: doc.updateTime,
                             submittedAt: Self.timestamp(doc.fields["createdAt"]?.timestampValue),
                             reviewedAt: Self.timestamp(doc.fields["reviewedAt"]?.timestampValue),
                             reviewerUID: doc.fields["reviewedBy"]?.stringValue)
    }
}
