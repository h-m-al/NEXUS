import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif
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
    var feedback: String? = nil
    var revision: String? = nil
    var mayWithdraw: Bool { ["draft","pending","approved"].contains(status) }
    var statusLabel: String {
        switch status {
        case "draft": "Draft"
        case "pending": "Awaiting review"
        case "approved": "Published"
        case "withdrawn": "Withdrawn"
        case "removed": "Removed by moderation"
        case "rejected": "Not approved"
        default: "Status unavailable"
        }
    }

    @MainActor static func validID(_ id: String) -> Bool {
        LocalHighlightRepository.catalog.contains { $0.id == id } ||
            UUID(uuidString: id)?.uuidString.lowercased() == id
    }
    var entry: GamingHighlight {
        GamingHighlight(id: id, game: game, creator: owner, title: title, summary: "", breakdown: "",
                        symbol: "play.rectangle", sampleLikes: 0)
    }
}

// Firestore emits UTC timestamps with variable fractional precision. A trailing
// Z would sort an exact second after the fractions within that second.
nonisolated enum HighlightTime {
    static func key(_ stamp: String) -> Substring {
        stamp.hasSuffix("Z") ? stamp.dropLast() : stamp[...]
    }
}

nonisolated struct CommunityComment: Identifiable, Equatable {
    let id: String
    let author: String
    let body: String
    let postedAt: String

    static func displayNames(_ comments: [Self], viewer: String?) -> [String: String] {
        var names: [String: String] = [:]
        var number = 0
        for comment in comments where names[comment.author] == nil {
            if comment.author == viewer { names[comment.author] = "You" }
            else {
                number += 1
                names[comment.author] = "Player \(number)"
            }
        }
        return names
    }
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
        var updateTime: String?
        var id: String { String(name.split(separator: "/").last ?? "") }
        func string(_ key: String) throws -> String {
            guard let value = fields[key]?.stringValue else { throw CaseServiceIssue.invalidResponse }
            return value
        }
        func highlight() throws -> CommunityHighlight {
            guard let allow = fields["allowComments"]?.booleanValue, let created = fields["createdAt"]?.timestampValue,
                  UUID(uuidString: id)?.uuidString.lowercased() == id else { throw CaseServiceIssue.invalidResponse }
            return try CommunityHighlight(id: id, owner: string("ownerUID"), title: string("title"), game: string("game"),
                                          allowComments: allow, status: string("status"), createdAt: created, lounge: fields["lounge"]?.stringValue,
                                          feedback: fields["reviewFeedback"]?.stringValue, revision: updateTime)
        }
    }

    func approved() async throws -> [CommunityHighlight] { try await clips(field: "status", value: "approved") }
    func mine() async throws -> [CommunityHighlight] { try await clips(field: "ownerUID", value: uid) }
    func pending() async throws -> [CommunityHighlight] {
        guard account.identity?.isReviewer == true else { throw CaseServiceIssue.denied }
        return try await clips(field: "status", value: "pending")
    }

    nonisolated struct ProfileHighlight: Identifiable, Equatable {
        let id: String
        let title: String
        let game: String
    }

    /// A sample of published clips only, even if the viewer can also access drafts.
    func profileHighlights(owner: String) async throws -> [ProfileHighlight] {
        guard FirebaseIdentityService.validUID(owner) else { throw CaseServiceIssue.invalidResponse }
        let viewer = try uid
        let filters: [[String: Any]] = [("ownerUID", owner), ("status", "approved")].map { field, value in
            let comparison: [String: Any] = ["field": ["fieldPath": field], "op": "EQUAL", "value": ["stringValue": value]]
            return ["fieldFilter": comparison]
        }
        let filter: [String: Any] = ["compositeFilter": ["op": "AND", "filters": filters]]
        let limit = 3
        let rows = try await query(parent: "", group: collection, filter: filter, limit: limit)
        try Task.checkCancellation()
        guard account.identity?.userID == viewer else { throw IdentityIssue.signInAgain }
        guard rows.count <= limit, Set(rows.map(\.id)).count == rows.count else { throw CaseServiceIssue.invalidResponse }
        let prefix = account.configuration.databaseName + "/documents/" + collection + "/"
        return try rows.map { row in
            let clip = try row.highlight()
            guard row.name == prefix + clip.id, clip.owner == owner, clip.status == "approved" else {
                throw CaseServiceIssue.invalidResponse
            }
            return ProfileHighlight(id: clip.id, title: clip.title, game: clip.game)
        }
    }

    struct ClipPage {
        let clips: [CommunityHighlight]
        let next: ClipCursor?
    }

    struct ClipCursor {
        let reviewer: String
        let oldestFirst: Bool
        let submitted: String
        let id: String
    }

    func reviewPage(after cursor: ClipCursor? = nil, oldestFirst: Bool, pageSize: Int = 20) async throws -> ClipPage {
        guard let reviewer = account.identity, reviewer.isReviewer else { throw CaseServiceIssue.denied }
        guard (1...25).contains(pageSize) else { throw CaseServiceIssue.invalidInput("Choose a smaller page.") }
        let direction = oldestFirst ? "ASCENDING" : "DESCENDING"
        let order = ["createdAt", "__name__"].map { ["field": ["fieldPath": $0], "direction": direction] as [String: Any] }
        var query: [String: Any] = [
            "from": [["collectionId": collection]], "orderBy": order, "limit": pageSize + 1,
            "where": ["fieldFilter": ["field": ["fieldPath": "status"], "op": "EQUAL", "value": ["stringValue": "pending"]]]
        ]
        let prefix = account.configuration.databaseName + "/documents/" + collection + "/"
        if let cursor {
            guard cursor.reviewer == reviewer.userID, cursor.oldestFirst == oldestFirst,
                  UUID(uuidString: cursor.id)?.uuidString.lowercased() == cursor.id else {
                throw CaseServiceIssue.invalidInput("Refresh before loading the next page.")
            }
            query["startAt"] = ["before": false, "values": [["timestampValue": cursor.submitted],
                                                           ["referenceValue": prefix + cursor.id]]]
        }
        let data = try await request(path: ":runQuery", method: "POST", body: ["structuredQuery": query])
        try Task.checkCancellation()
        guard account.identity?.userID == reviewer.userID, account.identity?.isReviewer == true else {
            throw CaseServiceIssue.denied
        }
        struct Row: Decodable { let document: Document? }
        let rows = try JSONDecoder().decode([Row].self, from: data).compactMap(\.document)
        guard rows.count <= pageSize + 1, Set(rows.map(\.id)).count == rows.count else {
            throw CaseServiceIssue.invalidResponse
        }
        let items = try rows.map { row in
            let clip = try row.highlight()
            guard row.name == prefix + clip.id, clip.status == "pending", clip.revision != nil else {
                throw CaseServiceIssue.invalidResponse
            }
            return clip
        }
        guard items.count > pageSize else { return ClipPage(clips: items, next: nil) }
        let last = items[pageSize - 1]
        return ClipPage(clips: Array(items.prefix(pageSize)), next: ClipCursor(reviewer: reviewer.userID,
            oldestFirst: oldestFirst, submitted: last.createdAt, id: last.id))
    }

    private func clips(field: String, value: String) async throws -> [CommunityHighlight] {
        let filter: [String: Any] = ["fieldFilter": ["field": ["fieldPath": field],
                                                     "op": "EQUAL", "value": ["stringValue": value]]]
        let rows = try await query(parent: "", group: collection, filter: filter)
        return try rows.map { try $0.highlight() }.sorted { (HighlightTime.key($0.createdAt), $0.id) > (HighlightTime.key($1.createdAt), $1.id) }
    }

    func clip(_ id: String) async throws -> CommunityHighlight {
        guard UUID(uuidString: id)?.uuidString.lowercased() == id else { throw CaseServiceIssue.missing }
        let data = try await request(path: "/" + collection + "/" + id)
        let document = try JSONDecoder().decode(Document.self, from: data)
        guard document.id == id else { throw CaseServiceIssue.invalidResponse }
        return try document.highlight()
    }

    static func checkMP4(_ data: Data) throws {
        guard (12...maxBytes).contains(data.count), data.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8) else {
            throw CaseServiceIssue.invalidInput("Choose an MP4 file up to 8 MiB.")
        }
    }

    /// Keep the same ID on retry so a dropped upload or response can be resumed.
    func submit(id: UUID, title: String, game: String, allowComments: Bool, lounge: String? = nil, bytes: Data) async throws {
        try await transfer(id: id, title: title, game: game, allowComments: allowComments, lounge: lounge, bytes: bytes, forReview: true)
    }

    /// This stores the original submission privately. It must never put a row in
    /// the moderation queue or make the file readable by another player.
    func saveDraft(id: UUID, title: String, game: String, allowComments: Bool, lounge: String? = nil, bytes: Data) async throws {
        try await transfer(id: id, title: title, game: game, allowComments: allowComments, lounge: lounge, bytes: bytes, forReview: false)
    }

    private func transfer(id: UUID, title: String, game: String, allowComments: Bool, lounge: String?, bytes: Data,
                          forReview: Bool) async throws {
        let owner = try uid
        let caption = title.trimmingCharacters(in: .whitespacesAndNewlines)
        try SharingSafety.check(caption)
        guard (1...80).contains(caption.unicodeScalars.count), Self.games.contains(game) else {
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
            case "pending", "approved":
                guard forReview else { throw CaseServiceIssue.conflict }
                guard try await account.highlightMedia(id: id) == bytes else {
                    throw CaseServiceIssue.invalidInput("This upload already contains another video. Start a new highlight.")
                }
                return
            default: throw CaseServiceIssue.invalidInput("This upload was already reviewed. Start a new highlight to submit another clip.")
            }
        }
        try Task.checkCancellation()
        guard account.identity?.userID == owner else { throw IdentityIssue.signInAgain }
        do { _ = try await account.highlightMedia(id: id, bytes: bytes) }
        catch is CancellationError { throw CancellationError() }
        catch let waiting as FirebaseIdentityService.MediaNotReady { throw waiting }
        catch let rejected as CaseServiceIssue where rejected == .denied { throw rejected }
        catch {
            // The media server can persist the bytes and lose the acknowledgement.
            guard !Task.isCancelled, account.identity?.userID == owner,
                  let stored = try? await account.highlightMedia(id: id), stored == bytes else { throw error }
        }
        try Task.checkCancellation()
        guard account.identity?.userID == owner else { throw IdentityIssue.signInAgain }
        if !forReview {
            let saved = try await clip(key)
            guard saved.owner == owner, saved.status == "draft", saved.game == game, saved.title == caption,
                  saved.allowComments == allowComments, saved.lounge == lounge else { throw CaseServiceIssue.conflict }
            return
        }
        do { try await write(path: path, strings: ["status":"pending"]) }
        catch {
            guard let state = try? await clip(key), state.owner == owner,
                  ["pending","approved"].contains(state.status) else { throw error }
        }
    }

    /// Hide from the community and prevent further submissions under this ID.
    /// The private record remains available for prior reviews and reports.
    func withdraw(_ clip: CommunityHighlight) async throws {
        guard clip.owner == account.identity?.userID, clip.mayWithdraw,
              UUID(uuidString: clip.id)?.uuidString.lowercased() == clip.id else { throw CaseServiceIssue.denied }
        do {
            try await write(path: collection + "/" + clip.id, strings: ["status": "withdrawn"], timestamp: "withdrawnAt")
        } catch {
            guard let current = try? await self.clip(clip.id), current.owner == clip.owner,
                  current.status == "withdrawn" else { throw error }
        }
    }

    func decide(_ clip: CommunityHighlight, approve: Bool, feedback: String = "") async throws {
        guard account.identity?.isReviewer == true, try uid != clip.owner, clip.status == "pending",
              let id = UUID(uuidString: clip.id) else { throw CaseServiceIssue.denied }
        let reviewer = try uid
        let desired = approve ? "approved" : "rejected"
        guard let revision = clip.revision, !revision.isEmpty else { throw CaseServiceIssue.conflict }
        var fields = ["status": desired, "reviewedBy": reviewer]
        if approve { try Self.checkMP4(try await account.highlightMedia(id: id)) }
        else {
            guard let clean = SharingSafety.decisionReason(feedback, limit: 300) else {
                throw CaseServiceIssue.invalidInput("Explain the decision to the creator in 8–300 characters.")
            }
            fields["reviewFeedback"] = clean
        }
        try Task.checkCancellation()
        guard account.identity?.userID == reviewer, account.identity?.isReviewer == true else {
            throw CaseServiceIssue.denied
        }
        do {
            try await write(path: collection + "/" + clip.id, strings: fields, timestamp: "reviewedAt", revision: revision)
        } catch {
            // Version conflicts must never pass as our own success. Only reconcile a
            // dropped reply using the same reviewer, decision, feedback and subject.
            if let issue = error as? CaseServiceIssue, issue != .unavailable { throw issue }
            guard account.identity?.userID == reviewer,
                  let bytes = try? await request(path: "/" + collection + "/" + clip.id),
                  let saved = try? JSONDecoder().decode(Document.self, from: bytes),
                  saved.id == clip.id, saved.fields["ownerUID"]?.stringValue == clip.owner,
                  saved.fields["reviewedBy"]?.stringValue == reviewer, saved.fields["status"]?.stringValue == desired,
                  saved.fields["reviewFeedback"]?.stringValue == fields["reviewFeedback"] else { throw error }
        }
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
        }.sorted { (HighlightTime.key($0.postedAt), $0.id) < (HighlightTime.key($1.postedAt), $1.id) }
    }

    func comment(id: UUID, clip: String, body: String) async throws {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        try SharingSafety.check(text)
        guard CommunityHighlight.validID(clip), (1...500).contains(text.unicodeScalars.count) else {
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

    private func query(parent: String, group: String, filter: [String: Any]?, limit: Int? = nil) async throws -> [Document] {
        var query: [String: Any] = ["from":[["collectionId":group]]]
        query["where"] = filter
        if let limit { query["limit"] = limit }
        let path = (parent.isEmpty ? "" : "/" + parent) + ":runQuery"
        let data = try await request(path: path, method: "POST", body: ["structuredQuery":query])
        struct Row: Decodable { let document: Document? }
        return try JSONDecoder().decode([Row].self, from: data).compactMap(\.document)
    }

    private func write(path: String, strings: [String:String], flags: [String:Bool] = [:],
                       timestamp: String? = nil, create: Bool = false, revision: String? = nil) async throws {
        var fields: [String:[String:Any]] = strings.mapValues { ["stringValue":$0] }
        for (key,value) in flags { fields[key] = ["booleanValue":value] }
        let document = account.configuration.databaseName + "/documents/" + path
        var write: [String:Any] = ["update":["name":document, "fields":fields], "currentDocument":["exists":!create]]
        if let revision { write["currentDocument"] = ["updateTime": revision] }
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
        case 204 where bytes != nil && reply.0.isEmpty: return reply.0
        case 200 where bytes == nil:
            // A platform startup page must never count as a successful upload or clip.
            do { try FirebaseCommunityHighlights.checkMP4(reply.0) }
            catch { throw CaseServiceIssue.invalidResponse }
            return reply.0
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
        let cutoffs = try await mail.clearDates()
        let current = recent.filter { item in
            guard let cutoff = cutoffs[item.peer(for: viewer)] else { return true }
            return item.sentAt > cutoff
        }
        let friends = try await mail.invitations().filter(\.accepted)
        let choices = [creator].compactMap { $0 } + current.map { $0.peer(for: viewer) } + friends.map { $0.peer(for: viewer) }
        let blocked = try await mail.blockedPlayers()
        var seen = Set(blocked + [viewer])
        let candidates = choices.filter {
            !ConnectedMessageHistory.Thread.isClosed($0) && seen.insert($0).inserted
        }.prefix(8)
        var people: [Recipient] = []
        for id in candidates {
            try Task.checkCancellation()
            guard account.identity?.userID == viewer else { throw IdentityIssue.signInAgain }
            // Read only a shared card. A hidden card still permits an existing conversation.
            let profile = try? await FirebaseGamerCards(account: account).displayHandle(id)
            try Task.checkCancellation()
            guard account.identity?.userID == viewer else { throw IdentityIssue.signInAgain }
            let fallback = id == creator ? "Clip creator" : "Player · " + String(id.suffix(6))
            people.append(Recipient(id: id, label: profile.map { "@" + $0 } ?? fallback))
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
