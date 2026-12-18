import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

nonisolated struct ConnectedMessage: Identifiable, Equatable {
    let id: String
    let sender: String
    let recipient: String
    let body: String
    let sentAt: Date
    let serverTimestamp: String
    let readAt: Date?

    func peer(for viewer: String) -> String { sender == viewer ? recipient : sender }
}

/// A refresh reconnects the newest page to already loaded history before publishing it.
struct ConnectedMessageHistory {
    static let pageSize = 40
    private(set) var messages: [ConnectedMessage] = []
    private(set) var older: ConnectedMessage?

    struct Thread: Identifiable, Equatable {
        let id: String
        let latest: ConnectedMessage
        var unread: Bool
    }

    // Pages arrive newest first. An outgoing reply must not hide an earlier
    // unread message from the same player.
    func threads(for viewer: String) -> [Thread] {
        var threads: [Thread] = []
        var index: [String: Int] = [:]
        for message in messages where message.sender == viewer || message.recipient == viewer {
            let peer = message.peer(for: viewer)
            let unread = message.recipient == viewer && message.readAt == nil
            if let offset = index[peer] {
                if unread { threads[offset].unread = true }
            } else {
                index[peer] = threads.count
                threads.append(Thread(id: peer, latest: message, unread: unread))
            }
        }
        return threads
    }

    @MainActor
    func loading(more: Bool,
                 fetch: (ConnectedMessage?) async throws -> [ConnectedMessage]) async throws -> Self {
        if more && older == nil { return self }
        var batch = try await fetch(more ? older : nil)
        try Task.checkCancellation()
        var next = self
        if more {
            next.messages.append(contentsOf: batch)
        } else {
            var fresh = batch
            let indexes = Dictionary(uniqueKeysWithValues: messages.enumerated().map { ($1.id, $0) })
            while batch.count == Self.pageSize, let tail = batch.last {
                if let overlap = indexes[tail.id] {
                    next.messages = fresh + messages.dropFirst(overlap + 1)
                    return next
                }
                guard !messages.isEmpty else { break }
                batch = try await fetch(tail)
                try Task.checkCancellation()
                fresh.append(contentsOf: batch)
            }
            next.messages = fresh
        }
        next.older = batch.count == Self.pageSize ? batch.last : nil
        return next
    }
}

@MainActor
struct FirebaseDirectMessages {
    let account: FirebaseIdentityService
    let viewer: String

    private var root: URL { account.configuration.firestoreURL }
    private var prefix: String { account.configuration.databaseName + "/documents/" }

    private func checkedPeer(_ value: String) throws -> String {
        guard FirebaseIdentityService.validUID(value), value != viewer else {
            throw CaseServiceIssue.invalidInput("Enter another player’s account ID.")
        }
        return value
    }

    func openInbox() async throws {
        try await commit(["update": ["name": prefix + "mailboxes/" + viewer, "fields": ["active": ["booleanValue": true]]]])
    }

    private var preferencePath: String { "privatePreferences/" + viewer }

    func acceptsMessages() async throws -> Bool {
        struct Preferences: Decodable {
            struct Flag: Decodable { let booleanValue: Bool }
            struct Fields: Decodable { let acceptsMessages: Flag }
            let fields: Fields
        }
        do {
            let data = try await request(URLRequest(url: root.appendingPathComponent(preferencePath)))
            return try JSONDecoder().decode(Preferences.self, from: data).fields.acceptsMessages.booleanValue
        } catch CaseServiceIssue.missing { return true }
    }

    func setAcceptsMessages(_ value: Bool) async throws {
        let name = prefix + preferencePath
        let flag = ["booleanValue": value]
        let update: [String: Any] = ["update": ["name": name, "fields": ["acceptsMessages": flag]],
                                     "updateMask": ["fieldPaths": ["acceptsMessages"]],
                                     "currentDocument": ["exists": true]]
        do { try await commit(update) }
        catch let error as CaseServiceIssue where error == .missing || error == .conflict || error == .denied {
            // Create defaults once. If another device creates preferences first, change only this flag.
            do {
                try await commit(["update": ["name": name, "fields": ["acceptsMessages": flag,
                    "personalized": ["booleanValue": true], "discoverable": ["booleanValue": true]]],
                    "currentDocument": ["exists": false]])
            } catch let race as CaseServiceIssue where race == .conflict || race == .denied {
                try await commit(update)
            }
        }
    }

    func isBlocked(_ other: String) async throws -> Bool {
        let peer = try checkedPeer(other)
        do {
            _ = try await request(URLRequest(url: root.appendingPathComponent("mailboxes/\(viewer)/blocked/\(peer)")))
            return true
        } catch CaseServiceIssue.missing { return false }
    }

    func setBlocked(_ flag: Bool, peer other: String) async throws {
        let peer = try checkedPeer(other)
        let path = prefix + "mailboxes/\(viewer)/blocked/\(peer)"
        if flag {
            try await commit(["update": ["name": path, "fields": ["blocked": ["booleanValue": true]]]])
        } else {
            try await commit(["delete": path])
        }
    }

    func send(id: UUID, to other: String, body: String) async throws {
        let peer = try checkedPeer(other)
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...2000).contains(text.unicodeScalars.count) else {
            throw CaseServiceIssue.invalidInput("Enter a message of 1–2,000 characters.")
        }
        let fields = ["senderUID": viewer, "recipientUID": peer, "body": text].mapValues { ["stringValue": $0] }
        let name = prefix + "directMessages/" + id.uuidString
        do {
            try await commit(["update": ["name": name, "fields": fields],
                              "currentDocument": ["exists": false],
                              "updateTransforms": [["fieldPath": "sentAt", "setToServerValue": "REQUEST_TIME"]]])
        } catch let error as CaseServiceIssue where error == .conflict || error == .denied {
            // A retry with the same ID can confirm a previously committed write after a lost response.
            if let saved = try? await message(id: id.uuidString),
               saved.sender == viewer, saved.recipient == peer, saved.body == text { return }
            throw error
        }
    }

    func message(id: String) async throws -> ConnectedMessage {
        guard UUID(uuidString: id) != nil else { throw CaseServiceIssue.invalidInput("Invalid message ID.") }
        let data = try await request(URLRequest(url: root.appendingPathComponent("directMessages/" + id)))
        return try parse(JSONDecoder().decode(Document.self, from: data))
    }

    func markRead(_ item: ConnectedMessage) async throws {
        guard item.recipient == viewer, UUID(uuidString: item.id) != nil else { throw CaseServiceIssue.denied }
        guard item.readAt == nil else { return }
        do {
            try await commit(["transform": ["document": prefix + "directMessages/" + item.id,
                                            "fieldTransforms": [["fieldPath": "readAt", "setToServerValue": "REQUEST_TIME"]]],
                              "currentDocument": ["exists": true]])
        } catch let error as CaseServiceIssue where error == .denied || error == .conflict {
            if let saved = try? await message(id: item.id), saved.readAt != nil { return }
            throw error
        }
    }

    // Newest first. Both conversation directions use the same timestamp and document-ID cursor.
    func page(peer: String? = nil, after cursor: ConnectedMessage? = nil) async throws -> [ConnectedMessage] {
        func equals(_ field: String, _ value: String) -> [String: Any] {
            ["fieldFilter": ["field": ["fieldPath": field], "op": "EQUAL", "value": ["stringValue": value]]]
        }
        func direction(_ own: String, _ other: String) -> [String: Any] {
            guard let peer else { return equals(own, viewer) }
            return ["compositeFilter": ["op": "AND", "filters": [equals(own, viewer), equals(other, peer)]]]
        }
        if let peer { _ = try checkedPeer(peer) }
        var query: [String: Any] = [
            "from": [["collectionId": "directMessages"]],
            "where": ["compositeFilter": ["op": "OR", "filters": [direction("senderUID", "recipientUID"),
                                                                   direction("recipientUID", "senderUID")]]],
            "orderBy": ["sentAt", "__name__"].map { ["field": ["fieldPath": $0], "direction": "DESCENDING"] as [String: Any] },
            "limit": ConnectedMessageHistory.pageSize
        ]
        if let cursor {
            query["startAt"] = ["before": false, "values": [["timestampValue": cursor.serverTimestamp],
                                                           ["referenceValue": prefix + "directMessages/" + cursor.id]]]
        }
        let data = try await post(":runQuery", ["structuredQuery": query])
        struct Row: Decodable { let document: Document? }
        let messages = try JSONDecoder().decode([Row].self, from: data).compactMap(\.document).map(parse)
        guard messages.allSatisfy({ peer == nil || $0.peer(for: viewer) == peer }) else { throw CaseServiceIssue.invalidResponse }
        return messages
    }

    private struct Document: Decodable {
        struct Field: Decodable { let stringValue: String?; let timestampValue: String? }
        let name: String
        let fields: [String: Field]
    }

    private func date(_ raw: String) throws -> Date {
        if let value = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw) { return value }
        return try Date.ISO8601FormatStyle().parse(raw)
    }

    private func parse(_ doc: Document) throws -> ConnectedMessage {
        let path = prefix + "directMessages/"
        let id = String(doc.name.dropFirst(path.count))
        guard doc.name.hasPrefix(path), UUID(uuidString: id) != nil,
              let sender = doc.fields["senderUID"]?.stringValue, let recipient = doc.fields["recipientUID"]?.stringValue,
              sender != recipient, sender == viewer || recipient == viewer, let body = doc.fields["body"]?.stringValue,
              let time = doc.fields["sentAt"]?.timestampValue else { throw CaseServiceIssue.invalidResponse }
        return try ConnectedMessage(id: id, sender: sender, recipient: recipient, body: body, sentAt: date(time),
                                    serverTimestamp: time, readAt: doc.fields["readAt"]?.timestampValue.map(date))
    }

    private func commit(_ write: [String: Any]) async throws { _ = try await post(":commit", ["writes": [write]]) }

    private func post(_ action: String, _ body: [String: Any]) async throws -> Data {
        var input = URLRequest(url: URL(string: root.absoluteString + action)!)
        input.httpMethod = "POST"
        input.setValue("application/json", forHTTPHeaderField: "Content-Type")
        input.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await request(input)
    }

    private func request(_ input: URLRequest) async throws -> Data {
        guard viewer == account.identity?.userID else { throw IdentityIssue.signInAgain }
        let (data, status) = try await account.authorized(input)
        guard (200..<300).contains(status) else {
            struct Failure: Decodable { struct Detail: Decodable { let status: String }; let error: Detail }
            let code = (try? JSONDecoder().decode(Failure.self, from: data))?.error.status
            if ["ALREADY_EXISTS", "FAILED_PRECONDITION", "ABORTED"].contains(code) { throw CaseServiceIssue.conflict }
            switch status {
            case 401, 403: throw CaseServiceIssue.denied
            case 404: throw CaseServiceIssue.missing
            case 409, 412: throw CaseServiceIssue.conflict
            default: throw CaseServiceIssue.unavailable
            }
        }
        return data
    }
}
