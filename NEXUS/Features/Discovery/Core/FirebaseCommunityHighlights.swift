import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

nonisolated struct CommunityHighlight: Identifiable, Equatable {
    let id: String
    let owner: String
    let title: String
    let game: String
    let allowComments: Bool
    let status: String
    let createdAt: String
    let lounge: String?

    @MainActor static func validID(_ id: String) -> Bool {
        LocalHighlightRepository.catalog.contains { $0.id == id } ||
            UUID(uuidString: id)?.uuidString.lowercased() == id
    }
    var entry: GamingHighlight {
        GamingHighlight(id: id, game: game, creator: owner, title: title, summary: "", breakdown: "",
                        symbol: "play.rectangle", sampleLikes: 0)
    }
}

nonisolated struct CommunityComment: Identifiable, Equatable {
    let id: String
    let author: String
    let body: String
    let postedAt: String
}

@MainActor
struct FirebaseCommunityHighlights {
    let account: FirebaseIdentityService
    static let games = ["VALORANT", "Rocket League", "Overwatch 2", "Apex Legends", "MW4"]
    static let maxBytes = 8 * 1024 * 1024
    private let collection = "communityHighlights"
    private var uid: String { get throws {
        guard let id = account.identity?.userID else { throw IdentityIssue.signInAgain }
        return id
    } }

    private struct Document: Decodable {
        struct Value: Decodable { let stringValue: String?; let booleanValue: Bool?; let timestampValue: String? }
        let name: String
        let fields: [String: Value]
        var id: String { String(name.split(separator: "/").last ?? "") }
        func string(_ key: String) throws -> String {
            guard let value = fields[key]?.stringValue else { throw CaseServiceIssue.invalidResponse }
            return value
        }
        func highlight() throws -> CommunityHighlight {
            guard let allow = fields["allowComments"]?.booleanValue, let created = fields["createdAt"]?.timestampValue,
                  UUID(uuidString: id)?.uuidString.lowercased() == id else { throw CaseServiceIssue.invalidResponse }
            return try CommunityHighlight(id: id, owner: string("ownerUID"), title: string("title"), game: string("game"),
                                          allowComments: allow, status: string("status"), createdAt: created, lounge: fields["lounge"]?.stringValue)
        }
    }

    func approved() async throws -> [CommunityHighlight] { try await clips(field: "status", value: "approved") }
    func mine() async throws -> [CommunityHighlight] { try await clips(field: "ownerUID", value: uid) }
    func pending() async throws -> [CommunityHighlight] {
        guard account.identity?.isReviewer == true else { throw CaseServiceIssue.denied }
        return try await clips(field: "status", value: "pending")
    }

    private func clips(field: String, value: String) async throws -> [CommunityHighlight] {
        let filter: [String: Any] = ["fieldFilter": ["field": ["fieldPath": field],
                                                     "op": "EQUAL", "value": ["stringValue": value]]]
        let rows = try await query(parent: "", group: collection, filter: filter)
        return try rows.map { try $0.highlight() }.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    }

    func clip(_ id: String) async throws -> CommunityHighlight {
        guard UUID(uuidString: id)?.uuidString.lowercased() == id else { throw CaseServiceIssue.missing }
        let data = try await request(path: "/" + collection + "/" + id)
        return try JSONDecoder().decode(Document.self, from: data).highlight()
    }

    static func checkMP4(_ data: Data) throws {
        guard (12...maxBytes).contains(data.count), data.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8) else {
            throw CaseServiceIssue.invalidInput("Choose an MP4 file up to 8 MiB.")
        }
    }

    /// Keep the same ID on retry so a dropped upload or response can be resumed.
    func submit(id: UUID, title: String, game: String, allowComments: Bool, lounge: String? = nil, bytes: Data) async throws {
        let owner = try uid
        let caption = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(caption.count), Self.games.contains(game) else {
            throw CaseServiceIssue.invalidInput("Choose a game and enter a caption of 1–80 characters.")
        }
        try Self.checkMP4(bytes)
        let key = id.uuidString.lowercased()
        let path = collection + "/" + key
        var metadata = ["ownerUID":owner, "title":caption, "game":game, "status":"draft"]
        if let lounge {
            guard FirebaseSquadCatalog.squad(forRoom: lounge) == nil,
                  try await FirebaseLoungeService(account: account).membership(room: lounge).joined else {
                throw CaseServiceIssue.invalidInput("Join this public lounge before linking it to a highlight.")
            }
            metadata["lounge"] = lounge
        }
        do {
            try await write(path: path, strings: metadata,
                            flags: ["allowComments":allowComments], timestamp: "createdAt", create: true)
        } catch let issue as CaseServiceIssue where issue == .conflict || issue == .denied {
            let existing = try await clip(key)
            guard existing.owner == owner, existing.title == caption, existing.game == game,
                  existing.allowComments == allowComments, existing.lounge == lounge else { throw CaseServiceIssue.conflict }
            switch existing.status {
            case "draft": break
            case "pending", "approved": return
            default: throw CaseServiceIssue.invalidInput("This upload was already reviewed. Start a new highlight to submit another clip.")
            }
        }
        _ = try await account.highlightMedia(id: id, bytes: bytes)
        do { try await write(path: path, strings: ["status":"pending"]) }
        catch {
            guard let state = try? await clip(key), state.owner == owner,
                  ["pending","approved"].contains(state.status) else { throw error }
        }
    }

    func decide(_ clip: CommunityHighlight, approve: Bool) async throws {
        guard account.identity?.isReviewer == true, try uid != clip.owner, clip.status == "pending",
              let id = UUID(uuidString: clip.id) else { throw CaseServiceIssue.denied }
        if approve { try Self.checkMP4(try await account.highlightMedia(id: id)) }
        try await write(path: collection + "/" + clip.id, strings: ["status":approve ? "approved" : "rejected",
                                                                   "reviewedBy":try uid], timestamp: "reviewedAt")
    }

    func liveLounge(for clip: CommunityHighlight) async throws -> String? {
        guard clip.status == "approved", let room = clip.lounge, FirebaseSquadCatalog.squad(forRoom: room) == nil else { return nil }
        let viewer = try uid
        if try await account.activeLoungeSuspensionEnd(for: viewer) != nil { return nil }
        let url = try FirebaseLoungeService(account: account).endpoint(room: room, uid: clip.owner)
        let (data, status) = try await account.authorizedPresence(URLRequest(url: url))
        guard status == 200 else { return nil }
        return (try JSONDecoder().decode(Bool?.self, from: data)) == true ? room : nil
    }

    func comments(_ clip: String) async throws -> [CommunityComment] {
        guard CommunityHighlight.validID(clip) else { throw CaseServiceIssue.missing }
        return try await query(parent: "highlightDiscussions/" + clip, group: "comments", filter: nil).map { row in
            guard let stamp = row.fields["postedAt"]?.timestampValue else { throw CaseServiceIssue.invalidResponse }
            return try CommunityComment(id: row.id, author: row.string("authorUID"), body: row.string("body"), postedAt: stamp)
        }.sorted { ($0.postedAt, $0.id) < ($1.postedAt, $1.id) }
    }

    func comment(id: UUID, clip: String, body: String) async throws {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CommunityHighlight.validID(clip), (1...500).contains(text.count) else {
            throw CaseServiceIssue.invalidInput("Write a comment of 1–500 characters.")
        }
        let path = "highlightDiscussions/\(clip)/comments/" + id.uuidString.lowercased()
        let owner = try uid
        do { try await write(path: path, strings: ["authorUID":owner,"body":text], timestamp: "postedAt", create: true) }
        catch let issue as CaseServiceIssue where issue == .conflict || issue == .denied {
            let data = try await request(path: "/" + path)
            let row = try JSONDecoder().decode(Document.self, from: data)
            guard try row.string("authorUID") == owner, try row.string("body") == text else { throw CaseServiceIssue.conflict }
        }
    }

    func remove(comment: String, clip: String) async throws {
        guard CommunityHighlight.validID(clip), UUID(uuidString: comment) != nil else { throw CaseServiceIssue.missing }
        _ = try await request(path: "/highlightDiscussions/\(clip)/comments/\(comment)", method: "DELETE")
    }

    private func query(parent: String, group: String, filter: [String: Any]?) async throws -> [Document] {
        var query: [String: Any] = ["from":[["collectionId":group]]]
        query["where"] = filter
        let path = (parent.isEmpty ? "" : "/" + parent) + ":runQuery"
        let data = try await request(path: path, method: "POST", body: ["structuredQuery":query])
        struct Row: Decodable { let document: Document? }
        return try JSONDecoder().decode([Row].self, from: data).compactMap(\.document)
    }

    private func write(path: String, strings: [String:String], flags: [String:Bool] = [:],
                       timestamp: String? = nil, create: Bool = false) async throws {
        var fields: [String:[String:Any]] = strings.mapValues { ["stringValue":$0] }
        for (key,value) in flags { fields[key] = ["booleanValue":value] }
        let document = account.configuration.databaseName + "/documents/" + path
        var write: [String:Any] = ["update":["name":document, "fields":fields], "currentDocument":["exists":!create]]
        if !create { write["updateMask"] = ["fieldPaths":Array(fields.keys)] }
        if let timestamp { write["updateTransforms"] = [["fieldPath":timestamp,"setToServerValue":"REQUEST_TIME"]] }
        _ = try await request(path: ":commit", method: "POST", body: ["writes":[write]])
    }

    private func request(path: String, method: String = "GET", body: [String:Any]? = nil) async throws -> Data {
        guard let url = URL(string: account.configuration.firestoreURL.absoluteString + path) else { throw CaseServiceIssue.invalidResponse }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, status) = try await account.authorized(req)
        if status == 400 {
            struct Failure: Decodable { struct Detail: Decodable { let status: String }; let error: Detail }
            if let code = try? JSONDecoder().decode(Failure.self, from: data).error.status,
               ["FAILED_PRECONDITION","ALREADY_EXISTS","ABORTED"].contains(code) { throw CaseServiceIssue.conflict }
        }
        switch status {
        case 200,204: return data
        case 401,403: throw CaseServiceIssue.denied
        case 404: throw CaseServiceIssue.missing
        case 409,412: throw CaseServiceIssue.conflict
        default: throw CaseServiceIssue.unavailable
        }
    }
}

@MainActor
enum SharedHighlight {
    static func message(id: String, title: String) -> String { "NEXUS highlight\n" + id + "\n" + title }
    static func preview(_ message: String) -> String {
        guard id(in: message) != nil else { return message }
        return "Highlight · " + message.components(separatedBy: "\n").dropFirst(2).joined(separator: " ")
    }
    static func id(in message: String) -> String? {
        let parts = message.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "NEXUS highlight",
              CommunityHighlight.validID(String(parts[1])) else { return nil }
        return String(parts[1])
    }
}

extension FirebaseIdentityService {
    func highlightMedia(id: UUID, bytes: Data? = nil) async throws -> Data {
        let reply: (Data, Int)
        do { reply = try await transferHighlightMedia(id: id, bytes: bytes) }
        catch IdentityIssue.unavailable { throw CaseServiceIssue.invalidInput("Cannot reach clip storage. Check the connection and retry.") }
        switch reply.1 {
        case 200, 204: return reply.0
        case 401, 403: throw CaseServiceIssue.denied
        case 409: throw CaseServiceIssue.invalidInput("A different file is already attached to this draft.")
        default: throw CaseServiceIssue.invalidInput("The clip file is unavailable. Check the media connection and retry.")
        }
    }
}

extension FirebaseCommunityHighlights {
    struct Recipient: Identifiable, Equatable {
        let id: String
        let label: String
    }

    func recipients(creator: String?) async throws -> [Recipient] {
        let viewer = try uid
        let mail = FirebaseDirectMessages(account: account, viewer: viewer)
        let recent = try await mail.page()
        var seen: Set<String> = [viewer]
        let candidates = ([creator].compactMap { $0 } + recent.map { $0.peer(for: viewer) })
            .filter { seen.insert($0).inserted }.prefix(8)
        var people: [Recipient] = []
        for id in candidates {
            try Task.checkCancellation()
            guard account.identity?.userID == viewer else { throw IdentityIssue.signInAgain }
            guard try await !mail.isBlocked(id) else { continue }
            // Read only a shared card. A hidden card still permits an existing conversation.
            let profile = try? await FirebaseGamerCards(account: account).read(id)
            let fallback = id == creator ? "Clip creator" : "Player · " + String(id.suffix(6))
            people.append(Recipient(id: id, label: profile.map { "@" + $0.card.handle } ?? fallback))
        }
        return people
    }

    func share(_ clip: GamingHighlight, to recipient: String, requestID: UUID) async throws {
        let viewer = try uid
        let peer = recipient.trimmingCharacters(in: .whitespacesAndNewlines)
        guard FirebaseIdentityService.validUID(peer), peer != viewer else {
            throw CaseServiceIssue.invalidInput("Choose another player to receive this clip.")
        }
        guard CommunityHighlight.validID(clip.id) else { throw CaseServiceIssue.missing }
        if UUID(uuidString: clip.id) != nil {
            guard try await self.clip(clip.id).status == "approved" else { throw CaseServiceIssue.missing }
        }
        let inbox = FirebaseDirectMessages(account: account, viewer: viewer)
        try await inbox.openInbox()
        try await inbox.send(id: requestID, to: peer, body: SharedHighlight.message(id: clip.id, title: clip.title))
    }
}
