import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A submission and its later decision are different events. The canonical
/// document and its server-assigned field are the event key. There is no
/// secondary telemetry write that could be lost, spoofed or double-counted.
nonisolated enum CommunityEvent: String, CaseIterable, Identifiable, Sendable {
    case clip = "Clip drafts started"
    case application = "Coach applications"
    case report = "Reports filed"
    case decision = "Reports reviewed"

    var id: Self { self }
    var collection: String {
        switch self {
        case .clip: "communityHighlights"
        case .application: "coachApplications"
        case .report, .decision: "moderationReports"
        }
    }
    var field: String { self == .decision ? "reviewedAt" : "createdAt" }
}

nonisolated struct ActivitySnapshot: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let kind: CommunityEvent
        let at: Date
    }
    let start: Date
    let end: Date
    let entries: [Entry]

    func count(_ kind: CommunityEvent) -> Int {
        entries.lazy.filter { $0.kind == kind }.count
    }

    enum Issue: Error, Equatable {
        case denied, malformed, tooMany, unavailable
    }
    static let maximum = 500

    // No message, voice, profile, evidence or staff-note fields are selected.
    // Keep document names only in this invocation for exact deduplication.
    static func request(_ event: CommunityEvent, since: Date, until: Date, base: URL) throws -> URLRequest {
        let field = ["fieldPath": event.field]
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func bound(_ op: String, _ time: Date) -> [String: Any] {
            ["fieldFilter": ["field": field, "op": op,
                             "value": ["timestampValue": formatter.string(from: time)]]]
        }
        let query: [String: Any] = [
            "from": [["collectionId": event.collection]],
            "select": ["fields": [field]],
            "where": ["compositeFilter": ["op": "AND", "filters": [
                bound("GREATER_THAN_OR_EQUAL", since), bound("LESS_THAN", until)
            ]]],
            "limit": maximum + 1
        ]
        guard let url = URL(string: base.absoluteString + ":runQuery") else { throw Issue.malformed }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["structuredQuery": query])
        return req
    }

    private struct Row: Decodable {
        struct Stamp: Decodable { let timestampValue: String? }
        struct Document: Decodable {
            let name: String
            let fields: [String: Stamp]
        }
        let document: Document?
        let readTime: String?
    }

    static func decode(_ data: Data, event: CommunityEvent, prefix: String) throws -> [Entry] {
        let rows = try JSONDecoder().decode([Row].self, from: data)
        guard !rows.isEmpty else { throw Issue.malformed }
        guard rows.compactMap(\.document).count <= maximum else { throw Issue.tooMany }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let whole = ISO8601DateFormatter()
        let path = prefix + "/documents/" + event.collection + "/"
        var seen: [String: Date] = [:]
        for row in rows {
            guard let doc = row.document else {
                guard row.readTime != nil else { throw Issue.malformed }
                continue
            }
            guard doc.name.hasPrefix(path), doc.name.count > path.count,
                  !doc.name.dropFirst(path.count).contains("/"),
                  let raw = doc.fields[event.field]?.timestampValue,
                  let at = fractional.date(from: raw) ?? whole.date(from: raw) else { throw Issue.malformed }
            if let previous = seen[doc.name], previous != at { throw Issue.malformed }
            seen[doc.name] = at
        }
        return seen.values.map { Entry(kind: event, at: $0) }
    }
}

@MainActor
struct FirestoreActivity {
    let account: FirebaseIdentityService

    func load(days: Int, now: Date = Date()) async throws -> ActivitySnapshot {
        guard let viewer = account.identity, viewer.isReviewer else { throw ActivitySnapshot.Issue.denied }
        guard [1, 7].contains(days) else { throw ActivitySnapshot.Issue.malformed }
        // Fixed half-open interval across all categories. Refresh replaces the
        // snapshot and never increments a local counter. No background polling.
        let end = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970))
        let start = end.addingTimeInterval(-86400 * Double(days))
        var entries: [ActivitySnapshot.Entry] = []
        for event in CommunityEvent.allCases {
            try Task.checkCancellation()
            guard account.identity == viewer else { throw ActivitySnapshot.Issue.denied }
            let request = try ActivitySnapshot.request(event, since: start, until: end,
                                                       base: account.configuration.firestoreURL)
            let (data, status) = try await account.authorized(request)
            guard account.identity == viewer, status != 403, status != 401 else {
                throw ActivitySnapshot.Issue.denied
            }
            guard status == 200 else { throw ActivitySnapshot.Issue.unavailable }
            entries += try ActivitySnapshot.decode(data, event: event, prefix: account.configuration.databaseName)
        }
        try Task.checkCancellation()
        return ActivitySnapshot(start: start, end: end, entries: entries.sorted { $0.at > $1.at })
    }
}
