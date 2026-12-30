import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
struct FirebaseHighlightReactions {
    let account: FirebaseIdentityService

    private struct Document: Decodable {
        struct Flag: Decodable { let booleanValue: Bool }
        let name: String
        let fields: [String: Flag]
    }

    private func collectionURL() throws -> URL {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        return account.configuration.firestoreURL
            .appendingPathComponent("privateHighlightReactions").appendingPathComponent(uid).appendingPathComponent("clips")
    }

    func load() async throws -> HighlightInteractions {
        let url = try collectionURL()
        struct Page: Decodable { let documents: [Document]?; let nextPageToken: String? }
        let prefix = account.configuration.databaseName + "/documents/privateHighlightReactions/"
            + (account.identity?.userID ?? "") + "/clips/"
        var interactions = HighlightInteractions()
        var cursor: String?
        var seen = Set<String>()
        repeat {
            var items = [URLQueryItem(name: "pageSize", value: "100")]
            if let cursor { items.append(URLQueryItem(name: "pageToken", value: cursor)) }
            let (data, status) = try await account.authorized(URLRequest(url: url.appending(queryItems: items)))
            try check(status)
            let page = try JSONDecoder().decode(Page.self, from: data)
            for doc in page.documents ?? [] {
                guard doc.name.hasPrefix(prefix) else { throw CaseServiceIssue.invalidResponse }
                let id = String(doc.name.dropFirst(prefix.count))
                guard CommunityHighlight.validID(id) else { throw CaseServiceIssue.invalidResponse }
                if doc.fields["liked"]?.booleanValue == true { interactions.liked.insert(id) }
                if doc.fields["saved"]?.booleanValue == true { interactions.saved.insert(id) }
            }
            cursor = page.nextPageToken
            if let cursor, !cursor.isEmpty, !seen.insert(cursor).inserted { throw CaseServiceIssue.invalidResponse }
        } while cursor?.isEmpty == false
        return interactions
    }

    /// Setting a single flag makes retries idempotent and preserves other clips and actions.
    func set(_ action: HighlightAction, to value: Bool, clipID: String) async throws {
        guard CommunityHighlight.validID(clipID) else {
            throw CaseServiceIssue.invalidInput("Choose a highlight from the catalog.")
        }
        let field = action == .like ? "liked" : "saved"
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        let resource = try collectionURL().appendingPathComponent(clipID)
        let url = resource.appending(queryItems: [URLQueryItem(name: "updateMask.fieldPaths", value: field)])
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["fields": [field: ["booleanValue": value]]])
        do {
            let (_, status) = try await account.authorized(request)
            try check(status)
        } catch {
            // A response can be lost after Firestore applied the patch. Read only
            // the affected document and never re-toggle or retry another user.
            switch error {
            case IdentityIssue.unavailable, CaseServiceIssue.unavailable: break
            default: throw error
            }
            let expected = account.configuration.databaseName + "/documents/privateHighlightReactions/" + uid + "/clips/" + clipID
            guard !Task.isCancelled, account.identity?.userID == uid,
                  let (data, status) = try? await account.authorized(URLRequest(url: resource)), status == 200,
                  account.identity?.userID == uid,
                  let confirmed = try? JSONDecoder().decode(Document.self, from: data),
                  confirmed.name == expected, confirmed.fields[field]?.booleanValue == value else { throw error }
        }
    }

    private func check(_ status: Int) throws {
        if status == 403 || status == 401 { throw CaseServiceIssue.denied }
        guard status == 200 else { throw CaseServiceIssue.unavailable }
    }
}
