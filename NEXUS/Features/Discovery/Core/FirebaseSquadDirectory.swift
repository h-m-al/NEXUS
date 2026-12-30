import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

nonisolated struct ConnectedSquadListing: Equatable, Identifiable {
    let id, ownerUID, title, goal, game, rank, language, style: String
    let capacity: Int
    var region: String? = nil
}

@MainActor
struct FirebaseSquadDirectory {
    let account: FirebaseIdentityService

    func create(_ listing: ConnectedSquadListing) async throws {
        guard account.identity?.userID == listing.ownerUID, FirebaseSquadCatalog.isCustom(listing.id) else {
            throw CaseServiceIssue.denied
        }
        let prefix = account.configuration.databaseName + "/documents/"
        try SharingSafety.check(listing.title, listing.goal)
        let text = ["ownerUID": listing.ownerUID, "title": listing.title, "goal": listing.goal, "game": listing.game,
                    "rank": listing.rank, "language": listing.language, "style": listing.style]
        var fields: [String: Any] = text.mapValues { ["stringValue": $0] }
        fields["capacity"] = ["integerValue": String(listing.capacity)]
        if let region = listing.region { fields["region"] = ["stringValue": region] }
        let writes: [[String: Any]] = [
            ["update": ["name": prefix + "squadListings/" + listing.id, "fields": fields], "currentDocument": ["exists": false]],
            ["update": ["name": prefix + "squadRosters/" + listing.id,
                        "fields": ["members": ["arrayValue": ["values": [["stringValue": listing.ownerUID]]]]]],
             "currentDocument": ["exists": false]]
        ]
        guard let url = URL(string: account.configuration.firestoreURL.absoluteString + ":commit") else { throw CaseServiceIssue.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["writes": writes])
        do { _ = try await send(request) }
        catch {
            guard let saved = try? await self.listing(listing.id), saved == listing else { throw error }
        }
    }

    private struct Document: Decodable {
        struct Value: Decodable { let stringValue, integerValue: String? }
        let name: String
        let fields: [String: Value]
    }

    private func parse(_ doc: Document) throws -> ConnectedSquadListing {
        let id = String(doc.name.split(separator: "/").last ?? "")
        guard doc.name == account.configuration.databaseName + "/documents/squadListings/" + id,
              FirebaseSquadCatalog.isCustom(id), let capacity = Int(doc.fields["capacity"]?.integerValue ?? ""),
              (2...16).contains(capacity), let owner = doc.fields["ownerUID"]?.stringValue,
              let title = doc.fields["title"]?.stringValue, let goal = doc.fields["goal"]?.stringValue,
              let game = doc.fields["game"]?.stringValue, let rank = doc.fields["rank"]?.stringValue,
              let language = doc.fields["language"]?.stringValue, let style = doc.fields["style"]?.stringValue else {
            throw CaseServiceIssue.invalidResponse
        }
        return ConnectedSquadListing(id: id, ownerUID: owner, title: title, goal: goal, game: game,
                                     rank: rank, language: language, style: style, capacity: capacity,
                                     region: doc.fields["region"]?.stringValue)
    }

    func listing(_ id: String) async throws -> ConnectedSquadListing {
        guard FirebaseSquadCatalog.isCustom(id) else { throw CaseServiceIssue.invalidInput("Choose a player squad.") }
        let url = account.configuration.firestoreURL.appendingPathComponent("squadListings/" + id)
        return try parse(JSONDecoder().decode(Document.self, from: await send(URLRequest(url: url))))
    }

    func listings() async throws -> [ConnectedSquadListing] {
        struct Page: Decodable { let documents: [Document]?; let nextPageToken: String? }
        let url = account.configuration.firestoreURL.appendingPathComponent("squadListings")
        var result: [ConnectedSquadListing] = []
        var cursor: String?
        repeat {
            var items = [URLQueryItem(name: "pageSize", value: "100")]
            if let cursor { items.append(.init(name: "pageToken", value: cursor)) }
            let body = try await send(URLRequest(url: url.appending(queryItems: items)))
            let page = try JSONDecoder().decode(Page.self, from: body)
            result += try (page.documents ?? []).map(parse)
            guard page.nextPageToken == nil || page.nextPageToken != cursor else { throw CaseServiceIssue.invalidResponse }
            cursor = page.nextPageToken
        } while cursor?.isEmpty == false
        return result
    }

    func joinedIDs() async throws -> Set<String> {
        guard let uid = account.identity?.userID,
              let url = URL(string: account.configuration.firestoreURL.absoluteString + ":runQuery") else { throw IdentityIssue.signInAgain }
        struct Row: Decodable { struct Ref: Decodable { let name: String }; let document: Ref? }
        var result = Set<String>()
        var after: String?
        repeat {
            var query: [String: Any] = ["from": [["collectionId": "squadRosters"]],
                "where": ["fieldFilter": ["field": ["fieldPath": "members"], "op": "ARRAY_CONTAINS", "value": ["stringValue": uid]]],
                "select": ["fields": [["fieldPath": "__name__"]]], "limit": 100,
                "orderBy": [["field": ["fieldPath": "__name__"], "direction": "ASCENDING"]]]
            if let after { query["startAt"] = ["values": [["referenceValue": after]], "before": false] }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["structuredQuery": query])
            let names = try JSONDecoder().decode([Row].self, from: await send(request)).compactMap { $0.document?.name }
            let prefix = account.configuration.databaseName + "/documents/squadRosters/"
            guard names.allSatisfy({ $0.hasPrefix(prefix) }), names.last == nil || names.last != after else { throw CaseServiceIssue.invalidResponse }
            result.formUnion(names.map { String($0.dropFirst(prefix.count)) })
            after = names.count == 100 ? names.last : nil
        } while after != nil
        return result
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, status) = try await account.authorized(request)
        guard (200..<300).contains(status) else {
            if status == 401 || status == 403 { throw CaseServiceIssue.denied }
            throw CaseServiceIssue.unavailable
        }
        return data
    }
}
