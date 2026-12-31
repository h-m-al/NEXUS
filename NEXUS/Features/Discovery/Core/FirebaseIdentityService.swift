import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

nonisolated enum FirebaseSquadCatalog {
    // The same six IDs and capacities are enforced by the squadRosters rules.
    static let capacities = ["rl-rotations": 3, "val-retakes": 5, "ow-dive": 5,
                                     "apex-route": 3, "rl-doubles": 2, "val-scrim": 5]

    static func isCustom(_ id: String) -> Bool {
        id.hasPrefix("squad-") && id.count == 42 && UUID(uuidString: String(id.dropFirst(6))) != nil
    }

    static func supports(_ id: String) -> Bool { capacities[id] != nil || isCustom(id) }

    static func squad(forRoom room: String) -> String? {
        guard room.hasPrefix("voice-") else { return nil }
        let id = String(room.dropFirst("voice-".count))
        return supports(id) ? id : nil
    }
}

/// Firebase uses project endpoints. Only the authenticated clip gateway can be hosted separately.
nonisolated struct FirebaseConfiguration: Equatable, Sendable {
    let projectID: String
    let webAPIKey: String
    let isEmulator: Bool
    let databaseOrigin: URL
    let highlightMediaBaseURL: URL

    static let emulator = FirebaseConfiguration(projectID: "demo-nexus", webAPIKey: "demo-local", isEmulator: true,
        databaseOrigin: URL(string: "http://127.0.0.1:9000")!, highlightMediaBaseURL: URL(string: "http://127.0.0.1:8787")!)

    static func selected(environment: [String: String], allowsEmulator: Bool) -> Self? {
        let project = environment["NEXUS_FIREBASE_PROJECT_ID"]
        let key = environment["NEXUS_FIREBASE_WEB_API_KEY"]
        guard project != nil || key != nil || environment["NEXUS_FIREBASE_DATABASE_URL"] != nil else { return allowsEmulator ? .emulator : nil }
        guard let project, let key, !project.hasPrefix("demo-"),
              project.range(of: #"^[a-z][a-z0-9-]{4,28}[a-z0-9]\z"#, options: .regularExpression) != nil,
              key.range(of: #"^[A-Za-z0-9_-]{20,128}\z"#, options: .regularExpression) != nil else { return nil }
        let address = environment["NEXUS_FIREBASE_DATABASE_URL"] ?? "https://\(project)-default-rtdb.firebaseio.com"
        guard address.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let parsed = URLComponents(string: address), parsed.scheme == "https", let host = parsed.host,
              parsed.port == nil, parsed.user == nil, parsed.password == nil, parsed.query == nil, parsed.fragment == nil,
              parsed.path.isEmpty || parsed.path == "/",
              host == "\(project)-default-rtdb.firebaseio.com" ||
                host.range(of: "^\(project)-default-rtdb\\.[a-z0-9-]+\\.firebasedatabase\\.app$", options: .regularExpression) != nil,
              let origin = URL(string: "https://" + host) else { return nil }
        let override = environment["NEXUS_HIGHLIGHT_MEDIA_URL"] ?? ""
        let addressForClips = override.isEmpty ? "https://us-central1-\(project).cloudfunctions.net/highlightMedia" : override
        guard let mediaURL = hostedMediaURL(addressForClips) else { return nil }
        return Self(projectID: project, webAPIKey: key, isEmulator: false, databaseOrigin: origin, highlightMediaBaseURL: mediaURL)
    }

    private static func hostedMediaURL(_ address: String) -> URL? {
        // Match the build script's HTTPS DNS name, optional port and plain route segments.
        // Exclude credentials, query strings, fragments, escapes and path traversal.
        let label = #"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"#
        let pattern = #"^https://(?:\#(label)\.)+[A-Za-z]{2,63}(?::[1-9][0-9]{0,4})?(?:/[A-Za-z0-9_~-][A-Za-z0-9._~-]*)*/?\z"#
        guard address.range(of: pattern, options: .regularExpression) != nil,
              let url = URL(string: address), (url.port ?? 443) <= 65535 else { return nil }
        return url
    }

    var label: String { isEmulator ? "Local Firebase emulator" : "Firebase · \(projectID)" }
    var databaseName: String { "projects/\(projectID)/databases/(default)" }
    var firestoreURL: URL {
        let host = isEmulator ? "http://127.0.0.1:8080" : "https://firestore.googleapis.com"
        return URL(string: "\(host)/v1/\(databaseName)/documents")!
    }

    func identityURL(method: String, refresh: Bool = false) -> URL {
        let host = refresh ? "securetoken.googleapis.com" : "identitytoolkit.googleapis.com"
        let origin = isEmulator ? "http://127.0.0.1:9099/\(host)" : "https://\(host)"
        let path = refresh ? "token" : "accounts:\(method)"
        return URL(string: "\(origin)/v1/\(path)?key=\(webAPIKey)")!
    }

    // Restricted Apple client keys require a bundle header for both Auth and
    // Secure Token. Never send it to the emulator or the separate media gateway.
    func identityRequest(method: String, refresh: Bool = false,
                         bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> URLRequest {
        var request = URLRequest(url: identityURL(method: method, refresh: refresh))
        request.httpMethod = "POST"
        if !isEmulator, let bundleIdentifier, !bundleIdentifier.isEmpty {
            request.setValue(bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        }
        return request
    }

    private init(projectID: String, webAPIKey: String, isEmulator: Bool, databaseOrigin: URL, highlightMediaBaseURL: URL) {
        self.projectID = projectID
        self.webAPIKey = webAPIKey
        self.isEmulator = isEmulator
        self.databaseOrigin = databaseOrigin
        self.highlightMediaBaseURL = highlightMediaBaseURL
    }
}

nonisolated struct ExternalIdentity: Equatable, Sendable {
    let userID: String
    let isReviewer: Bool
    let isCoach: Bool
    init(userID: String, isReviewer: Bool = false, isCoach: Bool = false) {
        self.userID = userID
        self.isReviewer = isReviewer
        self.isCoach = isCoach
    }
}

nonisolated struct SavedFirebaseSession: Codable, Equatable {
    let uid: String
    let refreshToken: String
}

@MainActor
protocol FirebaseSessionStore {
    func load() throws -> SavedFirebaseSession?
    func save(_ session: SavedFirebaseSession) throws
    func clear()
}

@MainActor
protocol AccountIdentityService {
    func signIn(email: String, password: String) async throws -> ExternalIdentity
    func register(email: String, password: String) async throws -> ExternalIdentity
    func requestPasswordReset(email: String) async throws
    func signOut()
}

nonisolated enum IdentityIssue: LocalizedError, Equatable {
    case invalidCredentials, invalidEmail, alreadyRegistered, weakPassword, throttled, unavailable, badResponse, signInAgain, accountDisabled
    var errorDescription: String? {
        switch self {
        case .accountDisabled: "This account has been disabled. Contact a moderator if you need help."
        case .invalidCredentials: "Check the email and password."
        case .invalidEmail: "Check the email address and try again."
        case .alreadyRegistered: "Try signing in or request a password reset."
        case .weakPassword: "Choose a longer password."
        case .throttled: "Too many requests. Try again later."
        case .unavailable: "Cannot reach Firebase. Check the connection and try again."
        case .badResponse: "Firebase returned an unreadable response."
        case .signInAgain: "Your session has ended. Sign in again."
        }
    }
}

nonisolated private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class FirebaseIdentityService: AccountIdentityService {
    typealias Transport = (URLRequest) async throws -> (Data, Int)
    let configuration: FirebaseConfiguration
    private let sessionStore: (any FirebaseSessionStore)?
    private let transport: Transport
    private let now: () -> Date
    private var epoch = UUID()
    // A sign-out and sign-in to the same UID also starts a different session.
    var sessionRevision: UUID { epoch }
    private var token: String?
    private var renewal: (id: UUID, task: Task<Void, Error>)?
    private var mediaProbe: (id: UUID, task: Task<Void, Error>)?
    private var mediaReadyAt: Date?
    private var sessionEndHandlers: [UUID: @MainActor (IdentityIssue) -> Void] = [:]
    private var refreshToken: String?
    private var expiresAt = Date.distantPast
    private(set) var identity: ExternalIdentity?

    convenience init(configuration: FirebaseConfiguration = .emulator, sessionStore: (any FirebaseSessionStore)? = nil,
                     transport: Transport? = nil) {
        self.init(configuration: configuration, now: { Date() }, sessionStore: sessionStore, transport: transport)
    }

    init(configuration: FirebaseConfiguration, now: @escaping () -> Date,
         sessionStore: (any FirebaseSessionStore)? = nil, transport: Transport?) {
        self.sessionStore = sessionStore
        self.configuration = configuration
        self.now = now
        if let transport {
            self.transport = transport
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.urlCache = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForRequest = 12
            // Limit a whole non-streaming request even if a slow peer keeps sending data.
            // The separate RTDB subscription session retains its own streaming lifetime.
            config.timeoutIntervalForResource = 180
            let session = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
            self.transport = { request in
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw IdentityIssue.unavailable }
                return (data, http.statusCode)
            }
        }
    }

    func signIn(email: String, password: String) async throws -> ExternalIdentity {
        try await enter(method: "signInWithPassword", email: email, password: password)
    }

    func register(email: String, password: String) async throws -> ExternalIdentity {
        try await enter(method: "signUp", email: email, password: password)
    }

    func requestPasswordReset(email: String) async throws {
        _ = try await send("sendOobCode", body: ["requestType": "PASSWORD_RESET", "email": email], reset: true)
    }

    @discardableResult
    func restoreSession() async throws -> ExternalIdentity? {
        if let identity { return identity }
        guard let saved = try sessionStore?.load() else { return nil }
        guard Self.validUID(saved.uid), !saved.refreshToken.isEmpty else {
            signOut()
            throw IdentityIssue.signInAgain
        }
        try await exchange(saved, expected: epoch)
        return identity
    }

    func signOut() { invalidate(.signInAgain) }

    private func invalidate(_ reason: IdentityIssue) {
        // Signing out an older window must not erase a different account remembered by another window.
        let remembered = try? sessionStore?.load()
        if identity == nil || remembered == nil || remembered?.uid == identity?.userID { sessionStore?.clear() }
        epoch = UUID()
        renewal?.task.cancel()
        renewal = nil
        mediaProbe?.task.cancel()
        mediaProbe = nil
        mediaReadyAt = nil
        leasing?.task.cancel()
        leasing = nil
        roomLease = nil
        identity = nil
        token = nil
        refreshToken = nil
        expiresAt = .distantPast
        let callbacks = Array(sessionEndHandlers.values)
        sessionEndHandlers.removeAll()
        for callback in callbacks { callback(reason) }
    }

    func onSessionEnd(_ callback: @escaping @MainActor () -> Void) -> UUID {
        onSessionInvalidated { _ in callback() }
    }

    func onSessionInvalidated(_ callback: @escaping @MainActor (IdentityIssue) -> Void) -> UUID {
        let id = UUID()
        sessionEndHandlers[id] = callback
        return id
    }

    func removeSessionEndHandler(_ id: UUID) { sessionEndHandlers[id] = nil }

    /// All Firestore calls use the same transport and an in-memory end-user token.
    func authorized(_ input: URLRequest) async throws -> (Data, Int) {
        guard identity != nil, let url = input.url,
              url.absoluteString.hasPrefix(configuration.firestoreURL.absoluteString + "/") ||
              url.absoluteString == configuration.firestoreURL.absoluteString + ":commit" ||
              url.absoluteString == configuration.firestoreURL.absoluteString + ":batchGet" ||
              url.absoluteString == configuration.firestoreURL.absoluteString + ":runQuery" else { throw IdentityIssue.signInAgain }
        return try await authenticated(input, usingQuery: false, firestore: true)
    }

    // This error is distinct from losing a PUT acknowledgement. No bytes were sent.
    nonisolated struct MediaNotReady: LocalizedError {
        var errorDescription: String? { "Clip storage isn’t ready. Wait a moment and retry." }
    }

    // Only an explicit media action can start this anonymous check. Concurrent callers
    // share one probe. It never invokes prepared(), refreshes a token or follows a redirect.
    private func checkMediaReadiness(_ base: URL, expected: UUID) async throws {
        if let mediaReadyAt, (0..<720).contains(now().timeIntervalSince(mediaReadyAt)) { return }
        let probe: (id: UUID, task: Task<Void, Error>)
        if let mediaProbe {
            probe = mediaProbe
        } else {
            guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { throw MediaNotReady() }
            parts.path = "/healthz"
            parts.query = nil
            parts.fragment = nil
            guard let url = parts.url else { throw MediaNotReady() }
            let task = Task { @MainActor in
                try check(expected)
                var ping = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 100)
                ping.setValue("text/plain", forHTTPHeaderField: "Accept")
                let (data, status) = try await execute(ping)
                try check(expected)
                guard status == 200, data == Data("nexus-media-ready-v1".utf8) else { throw MediaNotReady() }
                mediaReadyAt = now()
            }
            probe = (UUID(), task)
            mediaProbe = probe
        }
        defer { if mediaProbe?.id == probe.id { mediaProbe = nil } }
        do { try await probe.task.value }
        catch {
            try check(expected)
            throw MediaNotReady()
        }
        try check(expected)
    }

    // Both reads and writes use the build's gateway and the same non-redirecting ID-token transport.
    func transferHighlightMedia(id: UUID, bytes: Data?) async throws -> (Data, Int) {
        guard identity != nil else { throw IdentityIssue.signInAgain }
        let expected = epoch
        try check(expected)
        let base = configuration.highlightMediaBaseURL
        let hosted = !configuration.isEmulator && base.scheme == "https"
        let needsProbe = hosted && base.host?.lowercased().hasSuffix(".onrender.com") == true
        if needsProbe {
            try await checkMediaReadiness(base, expected: expected)
            try check(expected)
        }
        var request = URLRequest(url: base.appendingPathComponent(id.uuidString.lowercased()))
        if hosted { request.timeoutInterval = 120 }
        if let bytes {
            request.httpMethod = "PUT"
            request.httpBody = bytes
            request.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        } else {
            request.setValue("video/mp4", forHTTPHeaderField: "Accept")
        }
        let reply = try await authenticated(request, usingQuery: false)
        try check(expected)
        if needsProbe {
            mediaReadyAt = (reply.1 == 200 || reply.1 == 204) ? now() : nil
        }
        return reply
    }

    // A private room may be served by a supervised roster watcher or by
    // an authenticated on-demand grant service. Neither the room marker nor
    // a response from that service is authority. RTDB checks each user.
    private struct RoomLease {
        let room: String
        let checkedAt: Date
        let expires: Date
    }
    private var roomLease: RoomLease?
    private var leasing: (id: UUID, squad: String, task: Task<Bool, Error>)?


    // Only a document reference crosses this boundary. Firebase owns the
    // decision, subject, reviewer, session duration and server timestamps.
    enum FollowUp: String, Sendable {
        case coach, report, booking
    }

    @discardableResult
    func synchronize(_ event: FollowUp, reference: String) async throws -> Bool {
        guard let actor = identity else { throw IdentityIssue.signInAgain }
        switch event {
        case .coach:
            guard actor.isReviewer, actor.userID != reference, Self.validLoungeUID(reference),
                  reference.range(of: #"^[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil else {
                throw CaseServiceIssue.denied
            }
        case .report, .booking:
            guard event == .booking || actor.isReviewer, reference.utf8.count == 36,
                  UUID(uuidString: reference) != nil else { throw CaseServiceIssue.denied }
        }
        guard !configuration.isEmulator else { return false }
        let base = configuration.highlightMediaBaseURL
        guard base.scheme == "https", base.path.isEmpty || base.path == "/",
              base.query == nil, base.fragment == nil, base.user == nil, base.password == nil else {
            return false
        }
        let expected = epoch
        let url = base.appendingPathComponent("v1/resolve")
        // Keep record IDs and tokens off a reserve or media-only service.
        let ping = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 85)
        let (marker, status) = try await execute(ping)
        try check(expected)
        guard status == 200, marker == Data("nexus-actions-v1".utf8) else { return false }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 32)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        request.httpBody = try encoder.encode(["event": event.rawValue, "reference": reference])
        let (result, code) = try await authenticated(request, usingQuery: false)
        try check(expected)
        guard identity == actor else { throw IdentityIssue.signInAgain }
        if code == 401 || code == 403 { throw CaseServiceIssue.denied }
        return code == 200 && result == Data("nexus-confirmed-v1".utf8)
    }

    func endLease(_ squad: String) {
        if roomLease?.room == squad { roomLease = nil }
        if leasing?.squad == squad {
            leasing?.task.cancel()
            leasing = nil
        }
    }

    func maintainLease(_ squad: String, joining: Bool = false) async throws -> Bool {
        try Task.checkCancellation()
        guard let uid = identity?.userID, Self.validLoungeUID(uid),
              FirebaseSquadCatalog.supports(squad) else { throw IdentityIssue.signInAgain }
        guard !configuration.isEmulator else { return false }
        let expected = epoch
        let previous = roomLease.flatMap { $0.room == squad ? $0 : nil }
        if let previous {
            let clock = now()
            if clock >= previous.checkedAt && clock < previous.expires {
                if clock.timeIntervalSince(previous.checkedAt) < 7,
                   previous.expires.timeIntervalSince(clock) > 6 { return true }
            } else if !joining { throw CaseServiceIssue.denied }
        } else if !joining { return false }
        if let pending = leasing {
            guard pending.squad == squad else { throw IdentityIssue.unavailable }
            let ok = try await pending.task.value
            try check(expected)
            return ok
        }
        let id = UUID()
        let task = Task { @MainActor in
            try check(expected)
            let base = configuration.highlightMediaBaseURL
            guard base.scheme == "https", base.path.isEmpty || base.path == "/" else { return false }
            let url = base.appendingPathComponent("v1/squad-grants")
            let continuing = previous != nil && !joining
            if !continuing {
                // Never present credentials to a media-only installation.
                let ping = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 95)
                var (body, code) = try await execute(ping)
                try check(expected)
                // A waking service can return a transient gateway error. Retry
                // once, anonymously, without replaying a grant or a denial.
                if [502, 503, 504].contains(code) {
                    try await Task.sleep(for: .milliseconds(850))
                    try check(expected)
                    guard leasing?.id == id else { throw CancellationError() }
                    var retry = ping
                    retry.timeoutInterval = 5
                    (body, code) = try await execute(retry)
                    try check(expected)
                }
                guard code == 200, body == Data("nexus-squad-grants-v1".utf8) else { return false }
            }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["squad": squad])
            let started = now()
            var (body, code) = try await authenticated(request, usingQuery: false)
            try check(expected)
            // Two devices can request the same room concurrently. Retry a
            // conditional-write conflict once without extending the old grant.
            if [409, 429].contains(code), !continuing || (previous?.expires.timeIntervalSince(now()) ?? 0) > 4 {
                try await Task.sleep(for: .milliseconds(450))
                try check(expected)
                guard leasing?.id == id else { throw CancellationError() }
                request.timeoutInterval = 3
                (body, code) = try await authenticated(request, usingQuery: false)
                try check(expected)
            }
            if code == 401 || code == 403 { throw CaseServiceIssue.denied }
            struct Confirmation: Decodable { let ok: Bool; let expiresAt: Int64 }
            guard code == 200, body.count < 256,
                  let receipt = try? JSONDecoder().decode(Confirmation.self, from: body),
                  receipt.ok else { throw IdentityIssue.unavailable }
            let expires = Date(timeIntervalSince1970: Double(receipt.expiresAt) / 1000)
            let received = now()
            guard received >= started, (6...15).contains(expires.timeIntervalSince(received)),
                  try await hasSquadLoungeGrant(squad: squad, uid: uid) else { throw CaseServiceIssue.denied }
            try check(expected)
            let confirmed = now()
            guard confirmed >= received, expires.timeIntervalSince(confirmed) > 6,
                  leasing?.id == id else { throw CaseServiceIssue.denied }
            if continuing, let previous {
                guard confirmed < previous.expires, previous.expires < expires else { throw CaseServiceIssue.denied }
            }
            roomLease = RoomLease(room: squad, checkedAt: confirmed, expires: expires)
            return true
        }
        leasing = (id, squad, task)
        defer { if leasing?.id == id { leasing = nil } }
        let ok = try await task.value
        try check(expected)
        return ok
    }

    func hasSquadLoungeGrant(squad: String, uid: String) async throws -> Bool {
        guard identity?.userID == uid, Self.validLoungeUID(uid),
              FirebaseSquadCatalog.squad(forRoom: "voice-" + squad) == squad else { throw IdentityIssue.signInAgain }
        let url = configuration.databaseOrigin.appendingPathComponent("squadLounges/voice-" + squad + "/members/" + uid + ".json")
        let (data, status) = try await authenticated(URLRequest(url: url), usingQuery: true)
        if status == 401 || status == 403 { return false }
        guard status == 200 else { throw IdentityIssue.unavailable }
        return try JSONDecoder().decode(Bool?.self, from: data) == true
    }

    private func permitsPresenceURL(_ url: URL) -> Bool {
        let base = configuration.databaseOrigin.absoluteString
        if url.absoluteString.hasPrefix(base + "/loungePresence/") { return true }
        guard url.absoluteString.hasPrefix(base + "/squadLounges/") else { return false }
        let parts = url.pathComponents
        guard parts.count >= 4, parts[1] == "squadLounges", FirebaseSquadCatalog.squad(forRoom: parts[2]) != nil else { return false }
        return (parts.count == 4 && parts[3] == "presence.json") ||
            (parts.count == 5 && parts[3] == "presence" && parts[4].hasSuffix(".json"))
    }

    func authorizedPresence(_ input: URLRequest) async throws -> (Data, Int) {
        guard identity != nil, let url = input.url,
              permitsPresenceURL(url) else {
            throw IdentityIssue.signInAgain
        }
        return try await authenticated(input, usingQuery: true)
    }

    func authorizedVoiceSignal(_ input: URLRequest) async throws -> (Data, Int) {
        guard identity != nil, let url = input.url,
              url.absoluteString.hasPrefix(configuration.databaseOrigin.absoluteString + "/loungeVoice/") else {
            throw IdentityIssue.signInAgain
        }
        return try await authenticated(input, usingQuery: true)
    }

    static func validLoungeUID(_ uid: String) -> Bool {
        validUID(uid) && uid.rangeOfCharacter(from: CharacterSet(charactersIn: ".$#[]")) == nil &&
            uid == uid.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func loungeSuspensionURL(_ uid: String) -> URL {
        configuration.databaseOrigin.appendingPathComponent("loungeSuspensions").appendingPathComponent(uid + ".json")
    }

    func reviewerLoungeSuspension(for uid: String, setExpiry: Int64? = nil) async throws -> (Data, Int) {
        guard identity?.isReviewer == true, uid != identity?.userID, Self.validLoungeUID(uid) else {
            throw IdentityIssue.signInAgain
        }
        var request = URLRequest(url: loungeSuspensionURL(uid))
        if let setExpiry {
            request.httpMethod = "PUT"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(String(setExpiry).utf8)
        }
        return try await authenticated(request, usingQuery: true)
    }

    /// The database exposes this value to its owner only while the suspension is active on the server.
    func activeLoungeSuspensionEnd(for uid: String) async throws -> Date? {
        guard identity?.userID == uid, Self.validLoungeUID(uid) else {
            throw IdentityIssue.signInAgain
        }
        let url = loungeSuspensionURL(uid)
        let (data, status) = try await authenticated(URLRequest(url: url), usingQuery: true)
        guard status == 200, let milliseconds = try? JSONDecoder().decode(Double.self, from: data),
              milliseconds.isFinite else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }

    /// Prepare only an authenticated stream to this project's lounge subtree.
    func preparePresenceStream(_ input: URLRequest, refreshToken: Bool) async throws -> URLRequest {
        guard identity != nil, let url = input.url, input.httpMethod == "GET",
              permitsPresenceURL(url) else {
            throw IdentityIssue.signInAgain
        }
        return try await prepared(input, usingQuery: true, forceRefresh: refreshToken).request
    }

    private func prepared(_ input: URLRequest, usingQuery: Bool, forceRefresh: Bool) async throws -> (request: URLRequest, epoch: UUID) {
        let expected = epoch
        if forceRefresh || expiresAt.timeIntervalSince(now()) < 60 { try await renew(expected: expected) }
        try check(expected)
        guard let token else { throw IdentityIssue.signInAgain }
        var request = input
        if usingQuery {
            guard let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                throw IdentityIssue.badResponse
            }
            var items = [URLQueryItem(name: "auth", value: token)]
            if configuration.isEmulator { items.append(URLQueryItem(name: "ns", value: configuration.projectID + "-default-rtdb")) }
            parts.queryItems = items
            request.url = parts.url
        } else {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return (request, expected)
    }

    private func authenticated(_ input: URLRequest, usingQuery: Bool, firestore: Bool = false) async throws -> (Data, Int) {
        let (request, expected) = try await prepared(input, usingQuery: usingQuery, forceRefresh: false)
        let (data, status) = try await execute(request)
        try check(expected)
        // A Firestore request already in flight may have used a token that the lounge has since renewed.
        // A separate media gateway can reject a clip request for its own reasons.
        // Its denial must not wipe a valid Firebase session or the viewer's drafts.
        if status == 401, firestore, let token,
           request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)" {
            signOut()
            throw IdentityIssue.signInAgain
        }
        return (data, status)
    }

    private func check(_ expected: UUID) throws {
        try Task.checkCancellation()
        guard epoch == expected else { throw CancellationError() }
    }

    private func enter(method: String, email: String, password: String) async throws -> ExternalIdentity {
        signOut()
        let expected = epoch
        let data = try await send(method, body: ["email": email, "password": password, "returnSecureToken": true])
        try check(expected)
        struct Reply: Decodable { let localId: String; let idToken: String; let refreshToken: String?; let expiresIn: String? }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
              Self.validUID(reply.localId), !reply.idToken.isEmpty else { throw IdentityIssue.badResponse }
        let account = Self.identity(from: reply.idToken, userID: reply.localId)
        if let sessionStore {
            guard let refresh = reply.refreshToken, !refresh.isEmpty else { throw IdentityIssue.badResponse }
            try sessionStore.save(SavedFirebaseSession(uid: reply.localId, refreshToken: refresh))
        }
        identity = account
        token = reply.idToken
        refreshToken = reply.refreshToken
        expiresAt = now().addingTimeInterval(TimeInterval(reply.expiresIn ?? "") ?? 3600)
        return account
    }

    func refreshRoles() async throws -> ExternalIdentity {
        guard identity != nil else { throw IdentityIssue.signInAgain }
        try await renew(expected: epoch)
        guard let identity else { throw IdentityIssue.signInAgain }
        return identity
    }

    /// A reconnect may overlap a foreground write. Both share the same credential exchange.
    func verifyCurrentAccount() async throws {
        guard identity != nil else { throw IdentityIssue.signInAgain }
        try await renew(expected: epoch)
    }

    private func renew(expected: UUID) async throws {
        try check(expected)
        if let renewal {
            try await renewal.task.value
            return
        }
        let id = UUID()
        let task = Task { @MainActor in try await refresh(expected: expected) }
        renewal = (id, task)
        defer { if renewal?.id == id { renewal = nil } }
        try await task.value
    }

    private func refresh(expected: UUID) async throws {
        guard let refreshToken, let identity else { signOut(); throw IdentityIssue.signInAgain }
        try await exchange(SavedFirebaseSession(uid: identity.userID, refreshToken: refreshToken), expected: expected)
    }

    private func exchange(_ saved: SavedFirebaseSession, expected: UUID) async throws {
        var request = configuration.identityRequest(method: "", refresh: true)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let encoded = saved.refreshToken.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        request.httpBody = Data("grant_type=refresh_token&refresh_token=\(encoded)".utf8)
        let (data,status) = try await execute(request)
        try check(expected)
        // A separate scene may have signed out or selected another account during the exchange.
        if let sessionStore, try sessionStore.load() != saved { throw CancellationError() }
        // A rate limit is temporary. Keep the saved session but never expose an unverified identity.
        let code = status == 200 ? "" : Self.authError(data)
        if status == 429 || (status == 400 && code.hasPrefix("TOO_MANY_ATTEMPTS")) { throw IdentityIssue.throttled }
        if status == 400 || status == 401 || status == 403 {
            let reason: IdentityIssue = code == "USER_DISABLED" ? .accountDisabled : .signInAgain
            invalidate(reason)
            throw reason
        }
        struct Reply: Decodable { let id_token: String; let refresh_token: String; let expires_in: String; let user_id: String }
        guard status == 200 else { throw IdentityIssue.unavailable }
        guard let response = try? JSONDecoder().decode(Reply.self, from: data),
              !response.id_token.isEmpty, !response.refresh_token.isEmpty,
              let ttl = TimeInterval(response.expires_in), ttl > 0 else { throw IdentityIssue.badResponse }
        guard response.user_id == saved.uid else { signOut(); throw IdentityIssue.signInAgain }
        try sessionStore?.save(SavedFirebaseSession(uid: saved.uid, refreshToken: response.refresh_token))
        self.token = response.id_token
        self.refreshToken = response.refresh_token
        self.identity = Self.identity(from: response.id_token, userID: saved.uid)
        expiresAt = now().addingTimeInterval(ttl)
    }

    private func send(_ method: String, body: [String: Any], reset: Bool = false) async throws -> Data {
        var request = configuration.identityRequest(method: method)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data,status) = try await execute(request)
        if (200..<300).contains(status) { return data }
        let code = Self.authError(data)
        if status == 429 || code.hasPrefix("TOO_MANY_ATTEMPTS") { throw IdentityIssue.throttled }
        if status == 400 && code == "INVALID_EMAIL" { throw IdentityIssue.invalidEmail }
        if code == "USER_DISABLED" { throw IdentityIssue.accountDisabled }
        if reset && code == "EMAIL_NOT_FOUND" { return Data() }
        // Recovery has no password field. Unexpected errors must not look like a sent link.
        if reset { throw IdentityIssue.unavailable }
        if code == "EMAIL_EXISTS" { throw IdentityIssue.alreadyRegistered }
        if code.hasPrefix("WEAK_PASSWORD") { throw IdentityIssue.weakPassword }
        if status == 400 { throw IdentityIssue.invalidCredentials }
        throw IdentityIssue.unavailable
    }

    private static func authError(_ data: Data) -> String {
        struct Failure: Decodable { struct Detail: Decodable { let message: String }; let error: Detail }
        return (try? JSONDecoder().decode(Failure.self, from: data))?.error.message ?? ""
    }

    private func execute(_ request: URLRequest) async throws -> (Data, Int) {
        #if DEBUG && os(Windows)
        let began = Date()
        #endif
        do {
            try Task.checkCancellation()
            let response = try await transport(request)
            try Task.checkCancellation()
            return response
        } catch is CancellationError { throw CancellationError() }
        catch {
            #if DEBUG && os(Windows)
            // Only classify local emulator failures. Never print paths, bodies,
            // query parameters, identifiers, credentials or underlying errors.
            if let url = request.url, url.host == "127.0.0.1", url.scheme == "http",
               let port = url.port, [9099, 8080, 9000].contains(port) {
                let service = port == 9099 ? "auth" : (port == 8080 ? "firestore" : "realtime")
                let operation = url.path.hasSuffix(":commit") ? "commit" : (request.httpMethod == "GET" ? "read" : "request")
                let code = (error as? URLError)?.errorCode ?? 0
                print("Emulator transport", service, operation, code, Int(Date().timeIntervalSince(began) * 1000), "ms")
            }
            #endif
            throw IdentityIssue.unavailable
        }
    }

    static func validUID(_ uid: String) -> Bool {
        !uid.isEmpty && uid.utf8.count <= 128 && !uid.contains("/") && uid != "." && uid != ".." &&
        !uid.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }

    /// Claims from the authenticated Firebase response only affect presentation. Server rules enforce access.
    private static func identity(from token: String, userID: String) -> ExternalIdentity {
        let basic = ExternalIdentity(userID: userID)
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return basic }
        var base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        struct Claims: Decodable { let moderator: Bool?; let coach: Bool? }
        guard let bytes = Data(base64Encoded: base64), let claims = try? JSONDecoder().decode(Claims.self, from: bytes) else { return basic }
        return ExternalIdentity(userID: userID, isReviewer: claims.moderator == true, isCoach: claims.coach == true)
    }
}

// Compatibility with the Sprint 1 transport probe and the existing adapter test suite.
typealias EmulatorIdentityService = FirebaseIdentityService
