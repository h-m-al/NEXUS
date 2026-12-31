import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

nonisolated enum CaseCollection: String, CaseIterable, Identifiable, Sendable {
    case reports = "moderationReports", applications = "coachApplications"
    var id: Self { self }
    var title: String { self == .reports ? "Reports" : "Coach applications" }
    var ownerField: String { self == .reports ? "reporterUID" : "applicantUID" }
    var statuses: [ReviewStatus] { self == .reports ? [.pending, .actioned, .dismissed, .suspended, .elapsed, .removed, .warned, .banRequested, .banned, .banUnavailable, .accountSuspensionRequested, .accountSuspended, .accountSuspensionUnavailable] : [.pending, .approved, .rejected] }
    var decisions: [String] { statuses.filter { ![.pending, .elapsed, .banRequested, .banUnavailable, .accountSuspensionRequested, .accountSuspensionUnavailable].contains($0) }.map(\.rawValue) }
}

nonisolated enum ReviewStatus: String, Identifiable, Sendable {
    case pending, actioned, dismissed, approved, rejected, suspended, elapsed
    case removed, warned, banRequested, banned, banUnavailable
    case accountSuspensionRequested, accountSuspended, accountSuspensionUnavailable
    var id: Self { self }
    var label: String {
        switch self {
        case .accountSuspended: "Account suspension (7 days)"
        case .accountSuspensionRequested: "Account suspension awaiting enforcement"
        case .accountSuspensionUnavailable: "Account suspension unavailable"
        case .banned: "Permanent account ban"
        case .banRequested: "Account ban awaiting enforcement"
        case .banUnavailable: "Account ban unavailable"
        case .warned: "Player warning"
        case .removed: "Content removed"
        case .actioned: "Action taken"
        case .suspended: "Lounge suspension (7 days)"
        case .elapsed: "Suspension window elapsed unconfirmed"
        default: rawValue.capitalized
        }
    }
    var timeField: String { self == .pending ? "createdAt" : "reviewedAt" }
    var direction: String { self == .pending ? "ASCENDING" : "DESCENDING" }
}

nonisolated struct LoungeReportTarget: Equatable {
    let room: String
    let memberUID: String
    let label: String
    var subject: String { "lounge-" + room }
}

/// One case identifier for a retry. A report about someone else never
/// inherits this person's statement, even when both users share a room.
nonisolated struct ConnectedReportDraft: Equatable {
    let id = UUID()
    var subject = ""
    var reportedUID = ""
    var item: String?
    var member: LoungeReportTarget?
    var reason = ""
    var evidence = ""

    var hasEdits: Bool {
        let manual = item == nil && member == nil
        return [reason, evidence, manual ? subject : "", manual ? reportedUID : ""]
            .contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var linked: Bool { member != nil || item != nil }

    func matches(_ next: Self) -> Bool {
        linked && next.linked && subject == next.subject && reportedUID == next.reportedUID &&
            member?.room == next.member?.room
    }

    var issue: String? {
        for (text, limit, label) in [(subject, 180, "Item ID"), (reason, 300, "Reason"), (evidence, 4096, "Evidence")] {
            if text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count > limit {
                return "\(label) can have up to \(limit) characters."
            }
        }
        return nil
    }

    var ready: Bool {
        issue == nil && [subject, reason, evidence].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

nonisolated enum PlayerDecisionReason: String, CaseIterable, Sendable {
    case harassment = "Harassment", disruption = "Disruptive conduct", hate = "Hate speech"
    case spam = "Spam or scams", privacy = "Sharing private information", content = "Inappropriate content"
}

nonisolated struct ConnectedCase: Identifiable, Equatable, Sendable {
    /// A Firestore document ID is case-sensitive even when it is a UUID.
    static func reportID(from input: String) -> String? {
        let id = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.utf8.count == 36, UUID(uuidString: id) != nil else { return nil }
        return id
    }

    let id: String
    let collection: CaseCollection
    let owner: String
    let subject: String
    let detail: String
    let evidence: String
    let status: String
    let reviewNote: String?
    let version: String
    var submittedAt: Date? = nil
    var reviewedAt: Date? = nil
    var reviewerUID: String? = nil
    var reportedUID: String? = nil
    var suspensionRequestedAt: Date? = nil
    var banAppliedAt: Date? = nil
    var accountSuspensionEndsAt: Date? = nil
    var playerReason: PlayerDecisionReason? = nil

    var suspensionEndsAt: Date? { suspensionRequestedAt?.addingTimeInterval(7 * 24 * 60 * 60) }

    enum ReportFilter: String, CaseIterable {
        case all = "All", clips = "Clips", comments = "Comments", voice = "Voice", messages = "Messages", users = "Users"

        func includes(_ report: ConnectedCase, catalogIDs: Set<String> = []) -> Bool {
            switch self {
            case .all: true
            case .clips: report.subject.hasPrefix("comment/") || UUID(uuidString: report.subject) != nil
                || catalogIDs.contains(report.subject)
            case .comments: report.subject.hasPrefix("comment/")
            case .voice: report.subject.hasPrefix("lounge-")
            case .messages: report.subject.hasPrefix("dm-")
            case .users: report.reportedUID != nil || report.subject.hasPrefix("player-")
            }
        }
    }

    var displaySubject: String {
        if collection == .applications { return subject }
        if subject.hasPrefix("comment/") { return "Clip comment" }
        if subject.hasPrefix("dm-") { return "Direct message" }
        if subject.hasPrefix("player-") { return "Player profile" }
        if subject.hasPrefix("lounge-") { return "Lounge member" }
        if UUID(uuidString: subject) != nil { return "Community clip" }
        return subject
    }

    var removalPath: String? {
        guard collection == .reports, reportedUID != nil else { return nil }
        if UUID(uuidString: subject)?.uuidString.lowercased() == subject { return "communityHighlights/" + subject }
        let parts = subject.components(separatedBy: "/")
        if parts.count == 3, parts[0] == "comment",
           parts[1].range(of: #"^[a-z0-9-]{1,64}$"#, options: .regularExpression) != nil,
           UUID(uuidString: parts[2])?.uuidString.lowercased() == parts[2] {
            return "highlightDiscussions/" + parts[1] + "/comments/" + parts[2]
        }
        return nil
    }

    var hasStatement: Bool {
        !evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    enum DecisionReadback: Equatable {
        case unchanged, changed, resumeSuspension, recorded, otherDecision, otherReviewer
    }

    /// A cancelled or lost response is not permission to repeat the write. A
    /// separate read can establish the current result, never which device sent it.
    func readback(after original: Self, reviewer: String, requested: String) throws -> DecisionReadback {
        guard collection == original.collection, id == original.id, owner == original.owner,
              reportedUID == original.reportedUID, original.status == "pending",
              !version.isEmpty, collection.statuses.contains(where: { $0.rawValue == status })
        else { throw CaseServiceIssue.invalidResponse }
        guard original.decisions(for: reviewer).contains(requested) else { throw CaseServiceIssue.denied }
        if status == "pending" {
            if version == original.version {
                guard self == original else { throw CaseServiceIssue.invalidResponse }
                return .unchanged
            }
            return suspensionRequestedAt == nil ? .changed : .resumeSuspension
        }
        guard version != original.version, let reviewerUID, !reviewerUID.isEmpty else {
            throw CaseServiceIssue.invalidResponse
        }
        guard reviewerUID == reviewer else { return .otherReviewer }
        // Deferred enforcement can still be in progress. Never display an
        // unavailable or elapsed outcome as a successful enforcement.
        if status == requested ||
            (requested == "banned" && status == "banRequested") ||
            (requested == "accountSuspended" && status == "accountSuspensionRequested") { return .recorded }
        return .otherDecision
    }

    func decisions(for reviewer: String) -> [String] {
        guard status == "pending", reviewer != owner, reviewer != reportedUID else { return [] }
        if suspensionRequestedAt != nil { return ["suspended"] }
        if collection == .applications && !hasStatement { return ["rejected"] }
        return collection.decisions.filter { (!["suspended","warned","banned","accountSuspended"].contains($0) || reportedUID != nil) && ($0 != "removed" || removalPath != nil) }
    }
}

/// The directory publishes these two labels. Never use an account ID or
/// copy the private application statement into a public label.
nonisolated enum PublicCoachFields {
    static func issue(name: String, game: String, applicant: String, reviewer: String? = nil) -> String? {
        for (label, value) in [("Gaming alias", name), ("Game", game)] {
            guard (1...100).contains(value.unicodeScalars.count) else {
                return "\(label) must contain 1–100 characters."
            }
            for id in [applicant, reviewer ?? ""] where !id.isEmpty {
                if value == id || (id.utf16.count >= 16 && value.contains(id)) {
                    return "Keep account IDs out of public fields."
                }
            }
            do { try SharingSafety.check(value) }
            catch { return error.localizedDescription }
            guard safeLabel(value) else {
                return "\(label) needs a letter, single spaces and at most five digits. Leave out contact details and special symbols."
            }
        }
        return nil
    }

    private static func safeLabel(_ value: String) -> Bool {
        guard !value.hasPrefix(" "), !value.hasSuffix(" "), !value.contains("  "),
              value.unicodeScalars.elementsEqual(value.precomposedStringWithCompatibilityMapping.unicodeScalars)
        else { return false }
        var letter = false, digits = 0
        for scalar in value.unicodeScalars {
            guard !scalar.properties.isDefaultIgnorableCodePoint else { return false }
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: letter = true
            case .decimalNumber: digits += 1
            case .nonspacingMark, .spacingMark, .enclosingMark: break
            default:
                guard " _-'’:()&+".unicodeScalars.contains(scalar) else { return false }
            }
        }
        return letter && digits <= 5
    }
}

/// These outcomes need a staff-only record in the same commit as the public
/// decision. Never copy the public reason into it or synthesize a default.
nonisolated enum ReviewStaffNote {
    static func required(for outcome: String) -> Bool {
        ["approved", "accountSuspended", "banned"].contains(outcome)
    }

    static func issue(for outcome: String, explanation: String, context: String) -> String? {
        guard required(for: outcome) else { return nil }
        guard context.unicodeScalars.count <= 500 else {
            return "Keep the private staff note within 500 characters."
        }
        // Changing just casing, spacing or punctuation is not a separate note.
        func words(_ text: String) -> String {
            text.precomposedStringWithCompatibilityMapping.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let privateText = words(context)
        guard !privateText.isEmpty else { return "Add a private staff note describing what you checked." }
        guard privateText != words(explanation) else {
            return "Write a separate staff note that differs from the explanation."
        }
        return nil
    }
}

nonisolated enum CaseServiceIssue: LocalizedError, Equatable {
    case invalidInput(String), denied, conflict, missing, unavailable, invalidResponse, queueUnavailable
    var errorDescription: String? {
        switch self {
        case .invalidInput(let message): message
        case .denied: "This account does not have permission for that action."
        case .conflict: "The record already exists or another reviewer updated it. Refresh to see its current state."
        case .missing: "No record was found."
        case .queueUnavailable: "This queue is not ready. Ask the project owner to check the Firestore indexes."
        case .unavailable: "The database is unavailable. Check the connection and retry."
        case .invalidResponse: "The database returned an unexpected record. Refresh or contact the project owner."
        }
    }
}

@MainActor
struct FirebaseCaseService {
    let account: FirebaseIdentityService
    private var configuration: FirebaseConfiguration { account.configuration }
    private var documentPrefix: String { configuration.databaseName + "/documents/" }

    func submitReport(id: UUID, subject: String, reason: String, evidence: String, reportedUID: String? = nil) async throws {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        var fields = try ["reporterUID": uid, "subjectID": clean(subject, limit: 180, title: "Item identifier"),
                          "reason": clean(reason, limit: 300, title: "Reason"),
                          "evidence": clean(evidence, limit: 4096, title: "Evidence"), "status": "pending"]
        if let reportedUID {
            guard FirebaseIdentityService.validLoungeUID(reportedUID), reportedUID != uid else {
                throw CaseServiceIssue.invalidInput("Enter the reported player’s Firebase account ID.")
            }
            fields["reportedUID"] = reportedUID
        }
        try await create(.reports, id: id.uuidString, fields: fields)
    }

    /// Only an authenticated, missing document permits a first submission.
    /// A denied request or malformed owner must never look like an empty form.
    func myApplication() async throws -> ConnectedCase? {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        do {
            let saved = try await record(.applications, id: uid)
            guard account.identity?.userID == uid else { throw IdentityIssue.signInAgain }
            guard saved.owner == uid else { throw CaseServiceIssue.invalidResponse }
            return saved
        } catch CaseServiceIssue.missing {
            guard account.identity?.userID == uid else { throw IdentityIssue.signInAgain }
            return nil
        }
    }

    func apply(displayName: String, game: String, statement: String) async throws {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        try SharingSafety.check(displayName, game)
        let alias = try clean(displayName, limit: 100, title: "Gaming alias")
        let title = try clean(game, limit: 100, title: "Game")
        if let issue = PublicCoachFields.issue(name: alias, game: title, applicant: uid) {
            throw CaseServiceIssue.invalidInput(issue)
        }
        let fields = try ["applicantUID": uid, "displayName": alias, "game": title,
                          "statement": clean(statement, limit: 1000, title: "Coaching statement"), "status": "pending"]
        try await create(.applications, id: uid, fields: fields)
    }

    func record(_ collection: CaseCollection, id: String) async throws -> ConnectedCase {
        guard FirebaseIdentityService.validUID(id) else { throw CaseServiceIssue.invalidInput("Enter a valid record ID.") }
        let url = configuration.firestoreURL.appendingPathComponent(collection.rawValue).appendingPathComponent(id)
        let data = try await send(URLRequest(url: url))
        let document = try decode(WireDocument.self, data: data)
        let record = try parse(document, collection: collection)
        guard record.id == id else { throw CaseServiceIssue.invalidResponse }
        return record
    }

    struct Page {
        let records: [ConnectedCase]
        let next: String?
    }

    func queue(_ collection: CaseCollection, after cursor: String? = nil) async throws -> Page {
        guard account.identity?.isReviewer == true else { throw CaseServiceIssue.denied }
        let url = configuration.firestoreURL.appendingPathComponent(collection.rawValue)
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw CaseServiceIssue.invalidResponse }
        var items = [URLQueryItem(name: "pageSize", value: "30"), URLQueryItem(name: "orderBy", value: "createdAt desc")]
        if let cursor { items.append(URLQueryItem(name: "pageToken", value: cursor)) }
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let pageURL = components.url else { throw CaseServiceIssue.invalidResponse }
        let data = try await send(URLRequest(url: pageURL))
        struct Reply: Decodable { let documents: [WireDocument]?; let nextPageToken: String? }
        let reply = try decode(Reply.self, data: data)
        return try Page(records: (reply.documents ?? []).map { try parse($0, collection: collection) },
                        next: reply.nextPageToken.flatMap { $0.isEmpty ? nil : $0 })
    }

    struct ReviewCursor: Equatable {
        let collection: CaseCollection
        let status: ReviewStatus?
        let timestamp: String
        let documentID: String
        var oldestFirst: Bool? = nil
        var reviewer: String? = nil
    }

    struct ReviewPage {
        let records: [ConnectedCase]
        let next: ReviewCursor?
    }

    /// A nil status includes every record the caller may read. Sort by the immutable
    /// creation date for the visible queue. Legacy status-specific consumers keep
    /// their decision-date order. A UUID tie-break preserves sub-second pagination.
    func reviewQueue(_ collection: CaseCollection, status: ReviewStatus?, after cursor: ReviewCursor? = nil,
                     pageSize: Int = 25, oldestFirst: Bool? = nil) async throws -> ReviewPage {
        guard let reviewer = account.identity, reviewer.isReviewer else { throw CaseServiceIssue.denied }
        guard status.map({ collection.statuses.contains($0) }) ?? true, (1...25).contains(pageSize) else {
            throw CaseServiceIssue.invalidInput("Invalid queue filter or page size.")
        }
        let timeField = oldestFirst == nil ? status?.timeField ?? "createdAt" : "createdAt"
        let direction = oldestFirst.map { $0 ? "ASCENDING" : "DESCENDING" } ?? status?.direction ?? "DESCENDING"
        let order = [timeField, "__name__"].map { ["field": ["fieldPath": $0], "direction": direction] as [String: Any] }
        var query: [String: Any] = [
            "from": [["collectionId": collection.rawValue]], "orderBy": order, "limit": pageSize + 1
        ]
        if let status {
            query["where"] = ["fieldFilter": ["field": ["fieldPath": "status"], "op": "EQUAL",
                                            "value": ["stringValue": status.rawValue]]]
        }
        if let cursor {
            guard cursor.collection == collection, cursor.status == status, cursor.oldestFirst == oldestFirst,
                  cursor.reviewer == reviewer.userID, FirebaseIdentityService.validUID(cursor.documentID),
                  Self.timestamp(cursor.timestamp) != nil else {
                throw CaseServiceIssue.invalidInput("Refresh this queue to continue.")
            }
            let reference = documentPrefix + collection.rawValue + "/" + cursor.documentID
            query["startAt"] = ["before": false, "values": [["timestampValue": cursor.timestamp], ["referenceValue": reference]]]
        }
        let documents = try await queryDocuments(query)
        try Task.checkCancellation()
        guard account.identity?.userID == reviewer.userID, account.identity?.isReviewer == true else {
            throw CaseServiceIssue.denied
        }
        guard documents.count <= pageSize + 1 else { throw CaseServiceIssue.invalidResponse }
        let records = try documents.map { document in
            let record = try parse(document, collection: collection)
            guard status == nil || record.status == status?.rawValue,
                  Self.timestamp(document.fields[timeField]?.timestampValue) != nil
            else { throw CaseServiceIssue.invalidResponse }
            return record
        }
        guard Set(records.map(\.id)).count == records.count else { throw CaseServiceIssue.invalidResponse }
        guard records.count > pageSize else { return ReviewPage(records: records, next: nil) }
        let index = pageSize - 1
        guard let time = documents[index].fields[timeField]?.timestampValue else { throw CaseServiceIssue.invalidResponse }
        return ReviewPage(records: Array(records.prefix(pageSize)), next: ReviewCursor(
            collection: collection, status: status, timestamp: time, documentID: records[index].id,
            oldestFirst: oldestFirst, reviewer: reviewer.userID))
    }

    private func queryDocuments(_ query: [String: Any]) async throws -> [WireDocument] {
        let url = URL(string: configuration.firestoreURL.absoluteString + ":runQuery")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["structuredQuery": query])
        struct Row: Decodable { let document: WireDocument? }
        let data = try await send(request, querying: true)
        return try decode([Row].self, data: data).compactMap(\.document)
    }

    struct ReceiptCursor {
        let owner: String
        let createdAt: String
        let id: String
    }

    func myReports(after cursor: ReceiptCursor? = nil, pageSize: Int = 20) async throws
        -> (records: [ConnectedCase], next: ReceiptCursor?) {
        guard let owner = account.identity?.userID else { throw IdentityIssue.signInAgain }
        guard (1...25).contains(pageSize) else { throw CaseServiceIssue.invalidInput("Invalid receipt page size.") }
        let collection = CaseCollection.reports
        var query: [String: Any] = [
            "from": [["collectionId": collection.rawValue]],
            "where": ["fieldFilter": ["field": ["fieldPath": collection.ownerField], "op": "EQUAL", "value": ["stringValue": owner]]],
            "orderBy": ["createdAt", "__name__"].map { ["field": ["fieldPath": $0], "direction": "DESCENDING"] as [String: Any] },
            "limit": pageSize + 1
        ]
        if let cursor {
            guard cursor.owner == owner else { throw IdentityIssue.signInAgain }
            query["startAt"] = ["before": false, "values": [["timestampValue": cursor.createdAt],
                ["referenceValue": documentPrefix + collection.rawValue + "/" + cursor.id]]]
        }
        let documents = try await queryDocuments(query)
        let rows = try documents.map { try parse($0, collection: collection) }
        guard rows.count <= pageSize + 1, rows.allSatisfy({ $0.owner == owner && $0.submittedAt != nil }) else {
            throw CaseServiceIssue.invalidResponse
        }
        guard rows.count > pageSize else { return (rows, nil) }
        guard let stamp = documents[pageSize - 1].fields["createdAt"]?.timestampValue else { throw CaseServiceIssue.invalidResponse }
        return (Array(rows.prefix(pageSize)), ReceiptCursor(owner: owner, createdAt: stamp, id: rows[pageSize - 1].id))
    }

    private static func timestamp(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw))
            ?? (try? Date.ISO8601FormatStyle().parse(raw))
    }

    enum Evidence: Equatable {
        case clip(title: String, id: String)
        case comment(String)
    }

    /// Bind what the reviewer inspected to this case, reviewer, account and
    /// exact document update. Kept in memory only, never in the reporter's copy.
    struct InspectedContent: Equatable {
        let evidence: Evidence
        fileprivate let reportID: String
        fileprivate let reportVersion: String
        fileprivate let reviewer: String
        fileprivate let document: String
        fileprivate let contentVersion: String
    }

    func evidence(for item: ConnectedCase) async throws -> Evidence {
        try await content(for: item).evidence
    }

    func content(for item: ConnectedCase) async throws -> InspectedContent {
        guard let identity = account.identity, identity.isReviewer,
              identity.userID != item.owner, identity.userID != item.reportedUID,
              let path = item.removalPath else { throw CaseServiceIssue.denied }
        let document = try await verifiedContent(item, path: path)
        guard identity == account.identity else { throw CaseServiceIssue.denied }
        let evidence: Evidence
        if path.hasPrefix("communityHighlights/"), let title = document.fields["title"]?.stringValue {
            evidence = .clip(title: title, id: item.subject)
        } else {
            guard let body = document.fields["body"]?.stringValue else { throw CaseServiceIssue.invalidResponse }
            evidence = .comment(body)
        }
        return InspectedContent(evidence: evidence, reportID: item.id, reportVersion: item.version,
                                reviewer: identity.userID, document: document.name, contentVersion: document.updateTime)
    }

    private func verifiedContent(_ item: ConnectedCase, path: String) async throws -> WireDocument {
        let target = configuration.firestoreURL.appendingPathComponent(path)
        let document = try decode(WireDocument.self, data: try await send(URLRequest(url: target)))
        let clip = path.hasPrefix("communityHighlights/")
        guard document.name == documentPrefix + path,
              document.fields[clip ? "ownerUID" : "authorUID"]?.stringValue == item.reportedUID,
              !clip || document.fields["status"]?.stringValue == "approved" else {
            throw CaseServiceIssue.invalidInput("The reported item or its author changed. Refresh before deciding.")
        }
        // A user can delete a comment and reuse its ID. A fresh copy did not
        // exist when the original report was submitted.
        if !clip {
            guard let submitted = item.submittedAt,
                  let posted = Self.timestamp(document.fields["postedAt"]?.timestampValue), posted <= submitted else {
                throw CaseServiceIssue.conflict
            }
        }
        return document
    }

    /// This subdocument has a separate read policy. Do not merge it into the
    /// case, search model, decision alert, warning, or the reporter's receipt.
    func staffContext(for item: ConnectedCase) async throws -> String? {
        guard let identity = account.identity, identity.isReviewer, item.owner != identity.userID,
              item.reportedUID != identity.userID, FirebaseIdentityService.validUID(item.id) else { throw CaseServiceIssue.denied }
        let relative = item.collection.rawValue + "/" + item.id + "/reviewContext/staff"
        do {
            let request = URLRequest(url: configuration.firestoreURL.appendingPathComponent(relative))
            let doc = try decode(WireDocument.self, data: await send(request))
            guard doc.name == documentPrefix + relative, let note = doc.fields["context"]?.stringValue,
                  let author = doc.fields["author"]?.stringValue, author == item.reviewerUID,
                  account.identity?.userID == identity.userID, account.identity?.isReviewer == true
            else { throw CaseServiceIssue.invalidResponse }
            return note
        } catch CaseServiceIssue.missing { return nil }
    }

    /// The mutating operation may be used for its effect alone. Where the
    /// UI reports an outcome it must distinguish a worker request from a decision.
    @discardableResult
    func review(_ item: ConnectedCase, decision: String, note: String, playerReason: PlayerDecisionReason? = nil,
                staffContext: String = "", inspected: InspectedContent? = nil) async throws -> String {
        guard let identity = account.identity else { throw IdentityIssue.signInAgain }
        guard identity.isReviewer, item.owner != identity.userID, item.reportedUID != identity.userID else { throw CaseServiceIssue.denied }
        guard item.status == "pending", item.decisions(for: identity.userID).contains(decision) else { throw CaseServiceIssue.conflict }
        if item.suspensionRequestedAt == nil, SharingSafety.decisionReason(note) == nil {
            throw CaseServiceIssue.invalidInput("Explain the decision in 8–500 characters using a few different letters or numbers.")
        }
        if let issue = ReviewStaffNote.issue(for: decision, explanation: note, context: staffContext) {
            throw CaseServiceIssue.invalidInput(issue)
        }
        if decision == "approved", let issue = PublicCoachFields.issue(
            name: item.subject, game: item.detail, applicant: item.owner, reviewer: identity.userID
        ) { throw CaseServiceIssue.invalidInput(issue) }
        var extra = [[String: Any]]()
        if !staffContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard item.suspensionRequestedAt == nil, FirebaseIdentityService.validUID(item.id) else { throw CaseServiceIssue.conflict }
            let context = try clean(staffContext, limit: 500, title: "Staff context")
            extra.append(["update": [
                "name": documentPrefix + item.collection.rawValue + "/" + item.id + "/reviewContext/staff",
                "fields": ["context": ["stringValue": context], "author": ["stringValue": identity.userID]]],
                "currentDocument": ["exists": false],
                "updateTransforms": [["fieldPath": "createdAt", "setToServerValue": "REQUEST_TIME"]]])
        }
        if decision == "suspended" {
            return try await suspend(item, reviewer: identity.userID, note: note, playerReason: playerReason, extra: extra)
        }
        if decision == "warned" { return try await warn(item, reviewer: identity.userID, message: note, extra: extra) }
        let recorded = ["banned": "banRequested", "accountSuspended": "accountSuspensionRequested"][decision] ?? decision
        var fields = try ["status": recorded, "reviewedBy": identity.userID, "reviewNote": clean(note, limit: 500, title: "Review note")]
        if let playerReason, ["removed","accountSuspended"].contains(decision) {
            fields["playerReason"] = playerReason.rawValue
        }
        if decision == "removed", let path = item.removalPath {
            guard let inspected, inspected.reportID == item.id, inspected.reportVersion == item.version,
                  inspected.reviewer == identity.userID, inspected.document == documentPrefix + path else {
                throw CaseServiceIssue.invalidInput("Review the current original item before removing it.")
            }
            let document = try await verifiedContent(item, path: path)
            guard inspected.contentVersion == document.updateTime, identity == account.identity else {
                throw CaseServiceIssue.conflict
            }
            let clip = path.hasPrefix("communityHighlights/")
            var change: [String: Any]
            if clip {
                change = ["update": ["name": document.name, "fields": ["status": ["stringValue": "removed"],
                          "removalReport": ["stringValue": item.id]]], "updateMask": ["fieldPaths": ["status","removalReport"]]]
            } else {
                change = ["delete": document.name]
                // A terminal, non-public marker links the deletion to exactly
                // one atomic report decision without copying the comment text.
                let marker = document.name.replacingOccurrences(of: "/comments/", with: "/removals/")
                extra.append(["update": ["name": marker, "fields": ["reportID": ["stringValue": item.id]]],
                              "currentDocument": ["exists": false],
                              "updateTransforms": [["fieldPath": "removedAt", "setToServerValue": "REQUEST_TIME"]]])
            }
            change["currentDocument"] = ["updateTime": document.updateTime]
            var receipt = makeWrite(item.collection, id: item.id, fields: fields, timestamp: "reviewedAt")
            receipt["updateMask"] = ["fieldPaths": Array(fields.keys)]
            receipt["currentDocument"] = ["updateTime": item.version]
            var writes = [receipt, change]
            if let playerReason, let target = item.reportedUID {
                writes.append(noticeWrite(uid: target, id: item.id, message: "Content removed · " + playerReason.rawValue))
            }
            try await commit(writes + extra)
        } else { try await updateCase(item, fields: fields, timestamp: "reviewedAt", extra: extra) }
        return recorded
    }

    private func warn(_ item: ConnectedCase, reviewer: String, message: String, extra: [[String: Any]]) async throws -> String {
        guard item.collection == .reports, let target = item.reportedUID, FirebaseIdentityService.validUID(target) else {
            throw CaseServiceIssue.denied
        }
        let text = try clean(message, limit: 500, title: "Warning message")
        let fields = ["status": "warned", "reviewedBy": reviewer, "reviewNote": "Warning issued to the reported player."]
        var report = makeWrite(.reports, id: item.id, fields: fields, timestamp: "reviewedAt")
        report["currentDocument"] = ["updateTime": item.version]
        report["updateMask"] = ["fieldPaths": Array(fields.keys).sorted()]
        let warning = noticeWrite(uid: target, id: item.id, message: text, appealable: configuration.isEmulator)
        try await commit([report, warning] + extra)
        return "warned"
    }

    private func noticeWrite(uid: String, id: String, message text: String, appealable: Bool = false) -> [String: Any] {
        var fields: [String: Any] = ["message": ["stringValue": text], "acknowledgedAt": ["nullValue": NSNull()]]
        if appealable { fields["appealable"] = ["booleanValue": true] }
        return ["update": ["name": documentPrefix + "accountWarnings/\(uid)/notices/\(id)",
            "fields": fields], "currentDocument": ["exists": false],
            "updateTransforms": [["fieldPath": "issuedAt", "setToServerValue": "REQUEST_TIME"]]]
    }

    private func suspend(_ item: ConnectedCase, reviewer: String, note: String,
                         playerReason: PlayerDecisionReason?, extra: [[String: Any]]) async throws -> String {
        guard item.collection == .reports, let uid = item.reportedUID, uid != reviewer, uid != item.owner,
              FirebaseIdentityService.validLoungeUID(uid) else { throw CaseServiceIssue.denied }
        if item.suspensionRequestedAt == nil {
            var fields = try ["reviewNote": clean(note, limit: 500, title: "Review note"), "reviewedBy": reviewer]
            fields["playerReason"] = playerReason?.rawValue
            try await updateCase(item, fields: fields, timestamp: "suspensionRequestedAt", extra: extra)
        }
        let reserved = try await record(.reports, id: item.id)
        guard reserved.status == "pending", reserved.reportedUID == uid,
              let end = reserved.suspensionEndsAt else { throw CaseServiceIssue.conflict }
        // Reopening the pending report reuses the original server timestamp, including after an interrupted write.
        do {
            try await enforceLoungeSuspension(for: uid, until: end)
        } catch CaseServiceIssue.denied {
            // Firestore independently checks the deadline before accepting an unconfirmed, elapsed outcome.
            if end <= Date() {
                try await updateCase(reserved, fields: ["status": "elapsed"], timestamp: "reviewedAt")
                return "elapsed"
            }
            throw CaseServiceIssue.denied
        }
        if let category = reserved.playerReason {
            var receipt = makeWrite(.reports, id: reserved.id, fields: ["status": "suspended"], timestamp: "reviewedAt")
            receipt["currentDocument"] = ["updateTime": reserved.version]
            receipt["updateMask"] = ["fieldPaths": ["status"]]
            let notice = noticeWrite(uid: uid, id: reserved.id, message: "Lounge suspension (7 days) · " + category.rawValue)
            try await commit([receipt, notice])
        } else {
            try await updateCase(reserved, fields: ["status": "suspended"], timestamp: "reviewedAt")
        }
        return "suspended"
    }

    private func enforceLoungeSuspension(for uid: String, until end: Date) async throws {
        let millis = Int64((end.timeIntervalSince1970 * 1000).rounded(.up))
        let (_, status) = try await account.reviewerLoungeSuspension(for: uid, setExpiry: millis)
        if status == 200 { return }
        if status == 401 || status == 403 {
            // A longer existing suspension also satisfies this decision. The rules prevent shortening it.
            let (data, readStatus) = try await account.reviewerLoungeSuspension(for: uid)
            if readStatus == 200, let current = try? JSONDecoder().decode(Double.self, from: data),
               current >= Double(millis) { return }
            throw CaseServiceIssue.denied
        }
        throw CaseServiceIssue.unavailable
    }

    private func updateCase(_ item: ConnectedCase, fields: [String: String], timestamp: String, extra: [[String: Any]] = []) async throws {
        var write = makeWrite(item.collection, id: item.id, fields: fields, timestamp: timestamp)
        write["updateMask"] = ["fieldPaths": Array(fields.keys).sorted()]
        write["currentDocument"] = ["updateTime": item.version]
        try await commit([write] + extra)
    }

    private func clean(_ input: String, limit: Int, title: String) throws -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.unicodeScalars.count <= limit else {
            throw CaseServiceIssue.invalidInput("\(title) must contain 1–\(limit) characters.")
        }
        return text
    }

    private func create(_ collection: CaseCollection, id: String, fields: [String: String]) async throws {
        var write = makeWrite(collection, id: id, fields: fields, timestamp: "createdAt")
        write["currentDocument"] = ["exists": false]
        do { try await commit(write) }
        catch let issue as CaseServiceIssue where issue == .conflict || issue == .denied {
            // A connection can fail after the server has committed a write. Reusing the same ID is safe.
            if let existing = try? await record(collection, id: id), existing.owner == account.identity?.userID {
                let original = collection == .reports
                    ? [fields["subjectID"], fields["reason"], fields["evidence"]]
                    : [fields["displayName"], fields["game"], fields["statement"]]
                if original == [existing.subject, existing.detail, existing.evidence], existing.reportedUID == fields["reportedUID"] { return }
                throw CaseServiceIssue.conflict
            }
            throw issue
        }
    }

    private func makeWrite(_ collection: CaseCollection, id: String, fields: [String: String], timestamp: String) -> [String: Any] {
        ["update": ["name": documentPrefix + collection.rawValue + "/" + id,
                    "fields": fields.mapValues { ["stringValue": $0] }],
         "updateTransforms": [["fieldPath": timestamp, "setToServerValue": "REQUEST_TIME"]]]
    }

    private func commit(_ write: [String: Any]) async throws { try await commit([write]) }

    private func commit(_ writes: [[String: Any]]) async throws {
        let url = URL(string: configuration.firestoreURL.absoluteString + ":commit")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["writes": writes])
        let data = try await send(request)
        struct Reply: Decodable { let commitTime: String }
        guard try !decode(Reply.self, data: data).commitTime.isEmpty else { throw CaseServiceIssue.invalidResponse }
    }

    private func send(_ request: URLRequest, querying: Bool = false) async throws -> Data {
        let (data, status) = try await account.authorized(request)
        if (200..<300).contains(status) { return data }
        struct Failure: Decodable { struct Detail: Decodable { let status: String }; let error: Detail }
        let code = (try? JSONDecoder().decode(Failure.self, from: data))?.error.status
        if querying && code == "FAILED_PRECONDITION" { throw CaseServiceIssue.queueUnavailable }
        if status == 409 || ["ALREADY_EXISTS","FAILED_PRECONDITION","ABORTED"].contains(code) { throw CaseServiceIssue.conflict }
        if status == 403 { throw CaseServiceIssue.denied }
        if status == 404 { throw CaseServiceIssue.missing }
        if status == 400 { throw CaseServiceIssue.invalidResponse }
        throw CaseServiceIssue.unavailable
    }

    private struct WireDocument: Decodable {
        struct Field: Decodable { let stringValue: String?; let timestampValue: String? }
        let name: String
        let fields: [String: Field]
        let updateTime: String
    }

    private func decode<T: Decodable>(_ type: T.Type, data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw CaseServiceIssue.invalidResponse }
    }

    private func parse(_ doc: WireDocument, collection: CaseCollection) throws -> ConnectedCase {
        let prefix = documentPrefix + collection.rawValue + "/"
        guard doc.name.hasPrefix(prefix), !doc.updateTime.isEmpty else { throw CaseServiceIssue.invalidResponse }
        let id = String(doc.name.dropFirst(prefix.count))
        let isReport = collection == .reports
        guard FirebaseIdentityService.validUID(id),
              let owner = doc.fields[collection.ownerField]?.stringValue,
              let subject = doc.fields[isReport ? "subjectID" : "displayName"]?.stringValue,
              let detail = doc.fields[isReport ? "reason" : "game"]?.stringValue,
              let evidence = doc.fields[isReport ? "evidence" : "statement"]?.stringValue,
              let status = doc.fields["status"]?.stringValue, collection.statuses.contains(where: { $0.rawValue == status })
        else { throw CaseServiceIssue.invalidResponse }
        return ConnectedCase(id: id, collection: collection, owner: owner, subject: subject, detail: detail,
                             evidence: evidence, status: status, reviewNote: doc.fields["reviewNote"]?.stringValue, version: doc.updateTime,
                             submittedAt: Self.timestamp(doc.fields["createdAt"]?.timestampValue),
                             reviewedAt: Self.timestamp(doc.fields["reviewedAt"]?.timestampValue),
                             reviewerUID: doc.fields["reviewedBy"]?.stringValue, reportedUID: doc.fields["reportedUID"]?.stringValue,
                             suspensionRequestedAt: Self.timestamp(doc.fields["suspensionRequestedAt"]?.timestampValue),
                             banAppliedAt: Self.timestamp(doc.fields["banAppliedAt"]?.timestampValue),
                             accountSuspensionEndsAt: Self.timestamp(doc.fields["accountSuspensionEndsAt"]?.timestampValue),
                             playerReason: doc.fields["playerReason"]?.stringValue.flatMap(PlayerDecisionReason.init(rawValue:)))
    }
}
