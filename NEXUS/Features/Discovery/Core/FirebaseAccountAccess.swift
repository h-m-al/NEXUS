import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

nonisolated enum ConnectedAccountAccess: Equatable {
    case checking, available, suspended(until: Date), unavailable
}

@MainActor
struct FirebaseAccountAccess {
    let account: FirebaseIdentityService

    func current() async throws -> ConnectedAccountAccess { try await status().access }

    func status() async throws -> (access: ConnectedAccountAccess, reason: PlayerDecisionReason?) {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        let name = account.configuration.databaseName + "/documents/accountBans/" + uid
        let url = URL(string: account.configuration.firestoreURL.absoluteString + ":batchGet")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["documents": [name]])
        let (data, status) = try await account.authorized(request)
        if status == 401 || status == 403 { throw CaseServiceIssue.denied }
        guard status == 200 else { throw CaseServiceIssue.unavailable }
        struct Result: Decodable {
            struct Document: Decodable {
                struct Fields: Decodable {
                    struct Timestamp: Decodable { let timestampValue: String }
                    struct Text: Decodable { let stringValue: String }
                    let suspendedUntil: Timestamp
                    let playerReason: Text?
                }
                let name: String
                let fields: Fields
            }
            let found: Document?
            let missing: String?
            let readTime: String
        }
        guard let rows = try? JSONDecoder().decode([Result].self, from: data), rows.count == 1,
              let row = rows.first, let serverTime = date(row.readTime) else { throw CaseServiceIssue.invalidResponse }
        if row.missing == name { return (.available, nil) }
        guard let doc = row.found, doc.name == name, let until = date(doc.fields.suspendedUntil.timestampValue)
        else { throw CaseServiceIssue.invalidResponse }
        if until <= serverTime { return (.available, nil) }
        return (.suspended(until: until), doc.fields.playerReason.flatMap { PlayerDecisionReason(rawValue: $0.stringValue) })
    }

    private func date(_ raw: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw)) ?? (try? Date.ISO8601FormatStyle().parse(raw))
    }
}
