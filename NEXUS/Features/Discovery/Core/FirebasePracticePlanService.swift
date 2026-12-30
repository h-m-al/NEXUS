import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

nonisolated struct ConnectedPracticePlan: Equatable, Sendable {
    let title: String
    let game: String
    let objective: String
    let steps: [String]
    let debrief: String
}

nonisolated struct SessionPracticeSnapshot: Equatable, Sendable {
    let plan: ConnectedPracticePlan
    let version: String
}

nonisolated enum SessionPracticeIssue: LocalizedError, Equatable {
    case denied, changed, unavailable, invalidData

    var errorDescription: String? {
        switch self {
        case .denied: "Only the assigned coach can change the plan for a confirmed session. Participants can read it."
        case .changed: "The saved plan changed. Refresh before trying again."
        case .unavailable: "Could not reach the practice plan service. Try again."
        case .invalidData: "The session practice plan could not be read."
        }
    }
}

@MainActor
struct FirebasePracticePlanService {
    let account: FirebaseIdentityService

    func load(bookingID: String) async throws -> SessionPracticeSnapshot? {
        let url = try documentURL(bookingID)
        let (body, status) = try await account.authorized(URLRequest(url: url))
        if status == 404 { return nil }
        try check(status)
        return try snapshot(body, bookingID: bookingID)
    }

    func save(_ plan: ConnectedPracticePlan, bookingID: String, replacing version: String?) async throws -> SessionPracticeSnapshot {
        guard account.identity?.isCoach == true else { throw SessionPracticeIssue.denied }
        _ = try documentURL(bookingID)
        let fields: [String: Any] = [
            "title": ["stringValue": plan.title], "game": ["stringValue": plan.game],
            "objective": ["stringValue": plan.objective], "debrief": ["stringValue": plan.debrief],
            "steps": ["arrayValue": ["values": plan.steps.map { ["stringValue": $0] }]]
        ]
        let write: [String: Any] = ["update": ["name": documentName(bookingID), "fields": fields],
                                     "currentDocument": precondition(version)]
        let committed = try await commit(write)
        guard let newVersion = committed.writeResults.first?.updateTime else { throw SessionPracticeIssue.invalidData }
        return SessionPracticeSnapshot(plan: plan, version: newVersion)
    }

    func remove(bookingID: String, version: String) async throws {
        guard account.identity?.isCoach == true else { throw SessionPracticeIssue.denied }
        _ = try documentURL(bookingID)
        _ = try await commit(["delete": documentName(bookingID), "currentDocument": precondition(version)])
    }

    private func documentURL(_ bookingID: String) throws -> URL {
        guard UUID(uuidString: bookingID) != nil else { throw SessionPracticeIssue.invalidData }
        return account.configuration.firestoreURL.appendingPathComponent("bookings/\(bookingID)/practicePlans/assigned")
    }

    private func documentName(_ bookingID: String) -> String {
        account.configuration.databaseName + "/documents/bookings/\(bookingID)/practicePlans/assigned"
    }

    private func precondition(_ version: String?) -> [String: Any] {
        if let version { return ["updateTime": version] }
        return ["exists": false]
    }

    private struct CommitReply: Decodable {
        struct Result: Decodable { let updateTime: String? }
        let writeResults: [Result]
    }

    private func commit(_ write: [String: Any]) async throws -> CommitReply {
        guard let url = URL(string: account.configuration.firestoreURL.absoluteString + ":commit") else {
            throw SessionPracticeIssue.unavailable
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["writes": [write]])
        let (body, status) = try await account.authorized(request)
        try check(status)
        guard let reply = try? JSONDecoder().decode(CommitReply.self, from: body) else { throw SessionPracticeIssue.invalidData }
        return reply
    }

    private func check(_ status: Int) throws {
        switch status {
        case 200..<300: return
        case 401, 403: throw SessionPracticeIssue.denied
        case 400, 404, 409, 412: throw SessionPracticeIssue.changed
        default: throw SessionPracticeIssue.unavailable
        }
    }

    private func snapshot(_ data: Data, bookingID: String) throws -> SessionPracticeSnapshot {
        struct TextField: Decodable { let stringValue: String }
        struct Steps: Decodable {
            struct Values: Decodable { let values: [TextField] }
            let arrayValue: Values
        }
        struct Fields: Decodable {
            let title, game, objective, debrief: TextField
            let steps: Steps
        }
        struct Document: Decodable {
            let name, updateTime: String
            let fields: Fields
        }
        guard let doc = try? JSONDecoder().decode(Document.self, from: data),
              doc.name == documentName(bookingID),
              !doc.updateTime.isEmpty else { throw SessionPracticeIssue.invalidData }
        let f = doc.fields
        let plan = ConnectedPracticePlan(title: f.title.stringValue, game: f.game.stringValue,
                                         objective: f.objective.stringValue, steps: f.steps.arrayValue.values.map(\.stringValue),
                                         debrief: f.debrief.stringValue)
        return SessionPracticeSnapshot(plan: plan, version: doc.updateTime)
    }
}
