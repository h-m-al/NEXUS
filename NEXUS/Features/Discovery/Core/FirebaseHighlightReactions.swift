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
        let (data, status) = try await account.authorized(URLRequest(url: url))
        try check(status)
        struct Page: Decodable { let documents: [Document]? }
        let prefix = account.configuration.databaseName + "/documents/privateHighlightReactions/"
            + (account.identity?.userID ?? "") + "/clips/"
        guard let page = try? JSONDecoder().decode(Page.self, from: data) else { throw CaseServiceIssue.invalidResponse }
        var interactions = HighlightInteractions()
        for doc in page.documents ?? [] {
            guard doc.name.hasPrefix(prefix) else { throw CaseServiceIssue.invalidResponse }
            let id = String(doc.name.dropFirst(prefix.count))
            guard LocalHighlightRepository.catalog.contains(where: { $0.id == id }) else { throw CaseServiceIssue.invalidResponse }
            if doc.fields["liked"]?.booleanValue == true { interactions.liked.insert(id) }
            if doc.fields["saved"]?.booleanValue == true { interactions.saved.insert(id) }
        }
        return interactions
    }

    /// Setting a single flag makes retries idempotent and preserves other clips and actions.
    func set(_ action: HighlightAction, to value: Bool, clipID: String) async throws {
        guard LocalHighlightRepository.catalog.contains(where: { $0.id == clipID }) else {
            throw CaseServiceIssue.invalidInput("Choose a highlight from the catalog.")
        }
        let field = action == .like ? "liked" : "saved"
        let url = try collectionURL().appendingPathComponent(clipID)
            .appending(queryItems: [URLQueryItem(name: "updateMask.fieldPaths", value: field)])
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["fields": [field: ["booleanValue": value]]])
        let (_, status) = try await account.authorized(request)
        try check(status)
    }

    private func check(_ status: Int) throws {
        if status == 403 || status == 401 { throw CaseServiceIssue.denied }
        guard status == 200 else { throw CaseServiceIssue.unavailable }
    }
}
