import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
struct FirebaseSquadMembership {
    struct Roster: Equatable {
        let count: Int
        let joined: Bool
    }
    let account: FirebaseIdentityService

    func roster(_ squad: String) async throws -> Roster {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        guard FirebaseIdentityService.validUID(squad) else { throw CaseServiceIssue.invalidInput("Choose a catalog squad.") }
        let url = account.configuration.firestoreURL.appendingPathComponent("squadRosters").appendingPathComponent(squad)
        let (data, status) = try await account.authorized(URLRequest(url: url))
        if status == 404 { return Roster(count: 0, joined: false) }
        try check(status)
        struct Document: Decodable {
            struct Fields: Decodable {
                struct Members: Decodable {
                    struct ArrayField: Decodable {
                        struct Member: Decodable { let stringValue: String }
                        let values: [Member]?
                    }
                    let arrayValue: ArrayField
                }
                let members: Members
            }
            let fields: Fields
        }
        guard let doc = try? JSONDecoder().decode(Document.self, from: data) else { throw CaseServiceIssue.invalidResponse }
        let members = doc.fields.members.arrayValue.values ?? []
        return Roster(count: members.count, joined: members.contains { $0.stringValue == uid })
    }

    func join(_ squad: String) async throws -> Roster {
        try await change(squad, joining: true)
        return try await roster(squad)
    }

    func leave(_ squad: String, lounge: String) async throws -> Roster {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        // If clearing lounge presence fails, keep the seat and let the player retry both steps.
        try await FirebaseLoungeService(account: account).setJoined(false, room: lounge)
        guard account.identity?.userID == uid else { throw IdentityIssue.signInAgain }
        if try await roster(squad).joined {
            guard account.identity?.userID == uid else { throw IdentityIssue.signInAgain }
            try await change(squad, joining: false)
        }
        return try await roster(squad)
    }

    private func change(_ squad: String, joining: Bool) async throws {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        guard FirebaseIdentityService.validUID(squad) else { throw CaseServiceIssue.invalidInput("Choose a catalog squad.") }
        let name = account.configuration.databaseName + "/documents/squadRosters/" + squad
        let operation = joining ? "appendMissingElements" : "removeAllFromArray"
        let field: [String: Any] = ["fieldPath": "members", operation: ["values": [["stringValue": uid]]]]
        let write: [String: Any] = ["transform": ["document": name, "fieldTransforms": [field]]]
        let url = URL(string: account.configuration.firestoreURL.absoluteString + ":commit")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["writes": [write]])
        let (_, status) = try await account.authorized(request)
        if joining && status == 403 { throw CaseServiceIssue.invalidInput("A seat is unavailable. Refresh the squad to check its members.") }
        try check(status)
    }

    private func check(_ status: Int) throws {
        if status == 401 || status == 403 { throw CaseServiceIssue.denied }
        guard status == 200 else { throw CaseServiceIssue.unavailable }
    }
}
