import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
struct FirebasePlayerWarnings {
    struct Notice: Identifiable, Equatable {
        let id: String
        let message: String
        let issuedAt: Date
        let acknowledgedAt: Date?
        var appealable = false
        var appealedAt: Date?
        var withdrawnAt: Date?
    }
    struct Page { let notices: [Notice]; let next: String? }
    let account: FirebaseIdentityService

    private struct Document: Decodable {
        struct Field: Decodable { let stringValue: String?; let timestampValue: String?; let booleanValue: Bool? }
        let name: String
        let fields: [String: Field]
    }

    private func parent() throws -> URL {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        return account.configuration.firestoreURL.appendingPathComponent("accountWarnings").appendingPathComponent(uid)
    }

    func hasUnread() async throws -> Bool {
        let url = URL(string: try parent().absoluteString + ":runQuery")!
        let query: [String: Any] = ["from": [["collectionId": "notices"]],
            "where": ["unaryFilter": ["field": ["fieldPath": "acknowledgedAt"], "op": "IS_NULL"]], "limit": 1]
        struct Row: Decodable { let document: Document? }
        let rows = try JSONDecoder().decode([Row].self, from: await post(url, ["structuredQuery": query]))
        return rows.contains { $0.document != nil }
    }

    func page(after token: String? = nil) async throws -> Page {
        var query = [URLQueryItem(name: "pageSize", value: "20"), URLQueryItem(name: "orderBy", value: "issuedAt desc, __name__ desc")]
        if let token { query.append(URLQueryItem(name: "pageToken", value: token)) }
        let url = try parent().appendingPathComponent("notices").appending(queryItems: query)
        struct Reply: Decodable { let documents: [Document]?; let nextPageToken: String? }
        let reply = try JSONDecoder().decode(Reply.self, from: await send(URLRequest(url: url)))
        return Page(notices: try (reply.documents ?? []).map(parse), next: reply.nextPageToken)
    }

    func acknowledge(_ notice: Notice) async throws {
        guard notice.acknowledgedAt == nil else { return }
        guard UUID(uuidString: notice.id) != nil, let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        let path = "accountWarnings/" + uid + "/notices/" + notice.id
        let write: [String: Any] = ["transform": ["document": account.configuration.databaseName + "/documents/" + path,
            "fieldTransforms": [["fieldPath": "acknowledgedAt", "setToServerValue": "REQUEST_TIME"]]], "currentDocument": ["exists": true]]
        do { _ = try await post(URL(string: account.configuration.firestoreURL.absoluteString + ":commit")!, ["writes": [write]]) }
        catch CaseServiceIssue.denied {
            // Another device or a previous attempt may already have acknowledged this notice.
            let data = try await send(URLRequest(url: account.configuration.firestoreURL.appendingPathComponent(path)))
            guard try parse(JSONDecoder().decode(Document.self, from: data)).acknowledgedAt != nil else { throw CaseServiceIssue.denied }
        }
    }

    private func parse(_ doc: Document) throws -> Notice {
        guard let id = doc.name.split(separator: "/").last.map(String.init), UUID(uuidString: id) != nil,
              let message = doc.fields["message"]?.stringValue,
              let raw = doc.fields["issuedAt"]?.timestampValue, let issuedAt = date(raw) else { throw CaseServiceIssue.invalidResponse }
        let acknowledged = doc.fields["acknowledgedAt"]?.timestampValue.flatMap(date)
        guard let uid = account.identity?.userID,
              doc.name == account.configuration.databaseName + "/documents/accountWarnings/" + uid + "/notices/" + id
        else { throw CaseServiceIssue.invalidResponse }
        let appealable = doc.fields["appealable"]?.booleanValue == true
        let appealed = doc.fields["appealedAt"]?.timestampValue.flatMap(date)
        let withdrawn = doc.fields["withdrawnAt"]?.timestampValue.flatMap(date)
        guard (doc.fields["appealedAt"] == nil || (appealed != nil && acknowledged != nil && appealable)),
              (doc.fields["withdrawnAt"] == nil || (withdrawn != nil && appealed != nil)) else {
            throw CaseServiceIssue.invalidResponse
        }
        return Notice(id: id, message: message, issuedAt: issuedAt, acknowledgedAt: acknowledged,
                      appealable: appealable, appealedAt: appealed, withdrawnAt: withdrawn)
    }

    private func date(_ raw: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw)) ?? (try? Date.ISO8601FormatStyle().parse(raw))
    }

    private func post(_ url: URL, _ body: [String: Any]) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await send(request)
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, status) = try await account.authorized(request)
        if status == 401 || status == 403 { throw CaseServiceIssue.denied }
        guard status == 200 else { throw CaseServiceIssue.unavailable }
        return data
    }
}
