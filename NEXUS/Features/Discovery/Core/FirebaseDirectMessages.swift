import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Message drafts live in this signed-in workspace only. Each edit gets its own
/// request ID. A retry, reopening a sheet or going to a profile keeps the old ID.
nonisolated struct ConversationDrafts {
    struct Draft: Equatable {
        let text: String
        let id: UUID
    }
    private var owner: String?
    private var messages: [String: Draft] = [:]
    private var recent: [String] = []

    /// A brand-new conversation has no server row yet. Offer a route back to
    /// its unsent draft, without exposing the body in a notification or list.
    func unsentPeers(for viewer: String, excluding peers: Set<String>) -> [String] {
        guard owner == viewer else { return [] }
        return recent.filter { peer in
            guard peer != viewer, !peers.contains(peer), !ConnectedMessageHistory.Thread.isClosed(peer),
                  let draft = messages[peer] else { return false }
            return !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    func value(for viewer: String, peer: String) -> Draft? {
        guard owner == viewer, peer != viewer else { return nil }
        return messages[peer]
    }

    mutating func edit(_ text: String, viewer: String, peer: String) {
        guard !viewer.isEmpty, !peer.isEmpty, viewer != peer else { return }
        if owner != viewer { messages.removeAll(); recent.removeAll(); owner = viewer }
        guard text != messages[peer]?.text else { return }
        if text.isEmpty {
            messages[peer] = nil
            recent.removeAll { $0 == peer }
        } else {
            messages[peer] = Draft(text: text, id: UUID())
            if recent.first != peer {
                recent.removeAll { $0 == peer }
                recent.insert(peer, at: 0)
            }
        }
    }

    mutating func delivered(id: UUID, viewer: String, peer: String) {
        guard value(for: viewer, peer: peer)?.id == id else { return }
        messages[peer] = nil
        recent.removeAll { $0 == peer }
    }
}

nonisolated struct ConnectedMessage: Identifiable, Equatable {
    let id: String
    let sender: String
    let recipient: String
    let body: String
    let sentAt: Date
    let serverTimestamp: String
    let readAt: Date?

    func readReceiptTime(for viewer: String) -> Date? {
        viewer == sender && sender != recipient ? readAt : nil
    }

    /// A preloaded row or a covered screen is not evidence that the recipient saw it.
    func canAcknowledge(by viewer: String, visible: Bool, foreground: Bool, blocked: Bool) -> Bool {
        recipient == viewer && sender != viewer && readAt == nil && visible && foreground && !blocked &&
            !ConnectedMessageHistory.Thread.isClosed(sender)
    }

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

        var closed: Bool { Self.isClosed(id) }
        nonisolated static func isClosed(_ peer: String) -> Bool {
            peer.hasPrefix("closed-") && UUID(uuidString: String(peer.dropFirst(7))) != nil
        }
    }

    // Pages arrive newest first. An outgoing reply must not hide an earlier
    // unread message from the same player.
    func visible(to viewer: String, cleared: [String: Date]) -> [ConnectedMessage] {
        messages.filter { item in
            guard item.sender == viewer || item.recipient == viewer else { return false }
            guard let cutoff = cleared[item.peer(for: viewer)] else { return true }
            return item.sentAt > cutoff
        }
    }

    func threads(for viewer: String, cleared: [String: Date] = [:]) -> [Thread] {
        var threads: [Thread] = []
        var index: [String: Int] = [:]
        for message in visible(to: viewer, cleared: cleared) {
            let peer = message.peer(for: viewer)
            let unread = message.recipient == viewer && message.readAt == nil && !Thread.isClosed(peer)
            if let offset = index[peer] {
                if unread { threads[offset].unread = true }
            } else {
                index[peer] = threads.count
                threads.append(Thread(id: peer, latest: message, unread: unread))
            }
        }
        return threads
    }

    /// A normal refresh only rereads the newest page. For older messages in
    /// view, check the sender's outstanding receipts without replaying every page.
    @MainActor
    func checkingReceipts(viewer: String, peer: String, visible: Set<String>,
                          fetch: (String) async throws -> ConnectedMessage) async throws -> Self {
        guard !visible.isEmpty, messages.count > Self.pageSize else { return self }
        var next = self
        for index in messages.indices.dropFirst(Self.pageSize) {
            let old = messages[index]
            guard old.sender == viewer, old.recipient == peer, old.readAt == nil,
                  visible.contains(old.id) else { continue }
            try Task.checkCancellation()
            let fresh = try await fetch(old.id)
            try Task.checkCancellation()
            guard fresh.id == old.id, fresh.sender == viewer, fresh.recipient == peer,
                  fresh.serverTimestamp == old.serverTimestamp, fresh.body == old.body else {
                throw CaseServiceIssue.invalidResponse
            }
            if fresh.readAt != nil { next.messages[index] = fresh }
        }
        return next
    }

    @MainActor
    func loading(more: Bool, recheckReceipts: Bool = false,
                 fetch: (ConnectedMessage?) async throws -> [ConnectedMessage]) async throws -> Self {
        if more && older == nil { return self }
        // A repeated page must not loop, duplicate rows or trap on the
        // next refresh. Validate before exposing any partial result.
        var seen = more ? Set(messages.map(\.id)) : Set<String>()
        func validate(_ page: [ConnectedMessage]) throws {
            guard page.count <= Self.pageSize, page.allSatisfy({ !$0.id.isEmpty && seen.insert($0.id).inserted }) else {
                throw CaseServiceIssue.invalidResponse
            }
        }
        try Task.checkCancellation()
        var batch = try await fetch(more ? older : nil)
        try Task.checkCancellation()
        try validate(batch)
        var next = self
        if more {
            next.messages.append(contentsOf: batch)
        } else {
            var fresh = batch
            var indexes: [String:Int] = [:]
            for (index, old) in messages.enumerated() {
                guard indexes.updateValue(index, forKey: old.id) == nil else { throw CaseServiceIssue.invalidResponse }
            }
            while batch.count == Self.pageSize, let tail = batch.last {
                // After reading a thread, an older loaded page may contain a newly acknowledged
                // message. Refresh through that page once, retaining the fast path for polling.
                if let overlap = indexes[tail.id], !recheckReceipts || overlap == messages.count - 1 {
                    let rest = messages.dropFirst(overlap + 1)
                    guard !rest.contains(where: { seen.contains($0.id) }) else { throw CaseServiceIssue.invalidResponse }
                    next.messages = fresh + rest
                    return next
                }
                guard !messages.isEmpty else { break }
                batch = try await fetch(tail)
                try Task.checkCancellation()
                try validate(batch)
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
        do {
            if flag {
                try await commit(["update": ["name": path, "fields": ["blocked": ["booleanValue": true]]]])
            } else {
                try await commit(["delete": path])
            }
        } catch {
            guard account.identity?.userID == viewer, !Task.isCancelled,
                  (try? await isBlocked(peer)) == flag else { throw error }
        }
    }

    func send(id: UUID, to other: String, body: String) async throws {
        let peer = try checkedPeer(other)
        guard !ConnectedMessageHistory.Thread.isClosed(peer) else { throw CaseServiceIssue.denied }
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        try SharingSafety.check(text)
        guard (1...2000).contains(text.unicodeScalars.count) else {
            throw CaseServiceIssue.invalidInput("Enter a message of 1–2,000 characters.")
        }
        let fields = ["senderUID": viewer, "recipientUID": peer, "body": text].mapValues { ["stringValue": $0] }
        let name = prefix + "directMessages/" + id.uuidString
        do {
            try await commit(["update": ["name": name, "fields": fields],
                              "currentDocument": ["exists": false],
                              "updateTransforms": [["fieldPath": "sentAt", "setToServerValue": "REQUEST_TIME"]]])
        } catch {
            // A dropped HTTP response can follow a committed message. Never send a
            // replacement until we have reconciled this exact peer, ID and text.
            if !Task.isCancelled, account.identity?.userID == viewer,
               let saved = try? await message(id: id.uuidString), saved.id == id.uuidString,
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
        guard item.recipient == viewer, item.sender != viewer, !ConnectedMessageHistory.Thread.isClosed(item.sender),
              UUID(uuidString: item.id) != nil else { throw CaseServiceIssue.denied }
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
        guard let endpoint = URL(string: root.absoluteString + action) else { throw CaseServiceIssue.invalidInput("Invalid inbox address.") }
        var input = URLRequest(url: endpoint)
        input.httpMethod = "POST"
        input.setValue("application/json", forHTTPHeaderField: "Content-Type")
        input.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await request(input)
    }

    private func request(_ input: URLRequest) async throws -> Data {
        guard let current = account.identity?.userID else { throw IdentityIssue.signInAgain }
        // A queued action from a dismissed conversation belongs to its original
        // viewer. Cancel it without signing the newly selected account out.
        guard viewer == current else { throw CancellationError() }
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

nonisolated struct FriendInvitation: Equatable, Identifiable, Sendable {
    let sender: String
    let recipient: String
    let accepted: Bool
    let version: String
    var id: String { sender + "~" + recipient }
    func peer(for viewer: String) -> String { sender == viewer ? recipient : sender }
}

nonisolated struct FriendPrivacy: Equatable, Sendable {
    var messages = false
    var profile = false
    var version: String?
}

/// Only the two participants can read an invitation. A recipient must explicitly
/// accept it before additional visibility is available. Blocking always wins.
extension FirebaseDirectMessages {
    private struct Item: Decodable {
        struct Field: Decodable {
            let stringValue: String?
            let booleanValue: Bool?
            let timestampValue: String?
        }
        let name: String
        let updateTime: String
        let fields: [String: Field]
    }
    private struct Row: Decodable { let document: Item? }

    private static func validKey(_ uid: String) -> Bool {
        uid.range(of: #"^[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil
    }

    static func canAddress(_ uid: String, from viewer: String) -> Bool {
        uid != viewer && validKey(uid) && !ConnectedMessageHistory.Thread.isClosed(uid)
    }

    private func key(_ uid: String) throws -> String {
        guard Self.validKey(uid) else {
            throw CaseServiceIssue.invalidInput("Check the player ID and try again.")
        }
        return uid
    }

    func invite(_ other: String) async throws {
        let peer = try key(other.trimmingCharacters(in: .whitespacesAndNewlines))
        guard peer != viewer else { throw CaseServiceIssue.invalidInput("Choose another player.") }
        let name = try prefix + "playerInvites/" + key(viewer) + "~" + peer
        do {
            try await commit(["update": ["name": name, "fields": [
                "senderUID": ["stringValue": viewer], "recipientUID": ["stringValue": peer],
                "accepted": ["booleanValue": false]
            ] as [String: Any]], "currentDocument": ["exists": false]])
        } catch let issue as CaseServiceIssue where issue == .denied || issue == .conflict {
            throw CaseServiceIssue.invalidInput("This invite isn’t available. Check your requests, friends and blocked players.")
        }
    }

    func respond(to invitation: FriendInvitation, accept: Bool) async throws {
        let id = try key(invitation.sender) + "~" + key(invitation.recipient)
        guard invitation.sender != invitation.recipient, !invitation.version.isEmpty,
              viewer == invitation.sender || viewer == invitation.recipient else { throw CaseServiceIssue.denied }
        let name = prefix + "playerInvites/" + id
        var change: [String: Any] = ["currentDocument": ["updateTime": invitation.version]]
        if accept {
            guard !invitation.accepted, invitation.recipient == viewer else { throw CaseServiceIssue.denied }
            change["update"] = ["name": name, "fields": ["accepted": ["booleanValue": true]]]
            change["updateMask"] = ["fieldPaths": ["accepted"]]
        } else { change["delete"] = name }
        try await commit(change)
    }

    func invitations() async throws -> [FriendInvitation] {
        let filters = ["senderUID", "recipientUID"].map {
            ["fieldFilter": ["field": ["fieldPath": $0], "op": "EQUAL", "value": ["stringValue": viewer]] as [String: Any]]
        }
        let items = try await pages("playerInvites", parent: "", filter: ["compositeFilter": ["op": "OR", "filters": filters]])
        return try items.map { item in
            guard let from = item.fields["senderUID"]?.stringValue, let to = item.fields["recipientUID"]?.stringValue,
                  let accepted = item.fields["accepted"]?.booleanValue, from != to,
                  viewer == from || viewer == to, item.name == prefix + "playerInvites/" + from + "~" + to else {
                throw CaseServiceIssue.invalidResponse
            }
            return try FriendInvitation(sender: key(from), recipient: key(to), accepted: accepted, version: item.updateTime)
        }
    }

    func friendPrivacy() async throws -> FriendPrivacy {
        let path = "mailboxes/" + viewer + "/privacy/friends"
        do {
            let data = try await request(URLRequest(url: root.appendingPathComponent(path)))
            let item = try JSONDecoder().decode(Item.self, from: data)
            guard item.name == prefix + path, let messages = item.fields["messages"]?.booleanValue,
                  let profile = item.fields["profile"]?.booleanValue else { throw CaseServiceIssue.invalidResponse }
            return FriendPrivacy(messages: messages, profile: profile, version: item.updateTime)
        } catch CaseServiceIssue.missing { return FriendPrivacy() }
    }

    func savePrivacy(_ value: FriendPrivacy) async throws {
        let path = prefix + "mailboxes/" + viewer + "/privacy/friends"
        let version: [String: Any] = value.version.map { ["updateTime": $0] } ?? ["exists": false]
        try await commit(["update": ["name": path, "fields": [
            "messages": ["booleanValue": value.messages], "profile": ["booleanValue": value.profile]
        ]], "currentDocument": version])
    }

    func blockedPlayers() async throws -> [String] {
        let items = try await pages("blocked", parent: "mailboxes/" + viewer + "/")
        return try items.map { item in
            guard item.fields["blocked"]?.booleanValue == true, let id = item.name.split(separator: "/").last,
                  FirebaseIdentityService.validUID(String(id)), String(id) != viewer else { throw CaseServiceIssue.invalidResponse }
            return String(id)
        }
    }

    /// This timestamp affects only the viewer. No shared message, report or peer
    /// history is deleted when someone clears their own view.
    func clearConversation(with peer: String) async throws {
        guard viewer != peer else { throw CaseServiceIssue.denied }
        let path = try prefix + "mailboxes/" + viewer + "/cleared/" + key(peer)
        let previous = try await clearDate(for: peer)
        do {
            try await commit(["transform": ["document": path,
                "fieldTransforms": [["fieldPath": "clearedAt", "setToServerValue": "REQUEST_TIME"]]]])
        } catch {
            guard !Task.isCancelled, account.identity?.userID == viewer,
                  let saved = try? await clearDate(for: peer), saved > (previous ?? .distantPast) else { throw error }
        }
    }

    func clearDate(for peer: String) async throws -> Date? {
        let path = try "mailboxes/" + viewer + "/cleared/" + key(peer)
        do {
            let data = try await request(URLRequest(url: root.appendingPathComponent(path)))
            let item = try JSONDecoder().decode(Item.self, from: data)
            guard item.name == prefix + path, let stamp = item.fields["clearedAt"]?.timestampValue else {
                throw CaseServiceIssue.invalidResponse
            }
            return try date(stamp)
        } catch CaseServiceIssue.missing { return nil }
    }

    func clearDates() async throws -> [String: Date] {
        var values = [String: Date]()
        for item in try await pages("cleared", parent: "mailboxes/" + viewer + "/") {
            guard let timestamp = item.fields["clearedAt"]?.timestampValue,
                  let id = item.name.split(separator: "/").last else { throw CaseServiceIssue.invalidResponse }
            values[String(id)] = try date(timestamp)
        }
        return values
    }

    private func pages(_ collection: String, parent: String, filter: [String: Any]? = nil) async throws -> [Item] {
        let endpoint = parent.isEmpty ? ":runQuery" : "/" + parent.dropLast() + ":runQuery"
        let path = prefix + parent + collection + "/"
        var result = [Item]()
        var names = Set<String>()
        repeat {
            try Task.checkCancellation()
            var query: [String: Any] = ["from": [["collectionId": collection]],
                "orderBy": [["field": ["fieldPath": "__name__"], "direction": "ASCENDING"]], "limit": 100]
            if let filter { query["where"] = filter }
            if let name = result.last?.name {
                query["startAt"] = ["before": false, "values": [["referenceValue": name]]]
            }
            let data = try await post(String(endpoint), ["structuredQuery": query])
            let page = try JSONDecoder().decode([Row].self, from: data).compactMap(\.document)
            for item in page {
                guard item.name.hasPrefix(path), !item.name.dropFirst(path.count).contains("/"),
                      names.insert(item.name).inserted else { throw CaseServiceIssue.invalidResponse }
                result.append(item)
            }
            if page.count < 100 { return result }
        } while true
    }
}
