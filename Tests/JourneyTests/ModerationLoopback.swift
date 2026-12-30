import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import NexusDiscoveryCore

@MainActor
enum ModerationLoopback {
    static func url(_ original: URL) throws -> URL {
        guard var parts = URLComponents(url: original, resolvingAgainstBaseURL: false),
              parts.scheme == "http", parts.host == "127.0.0.1", let port = parts.port,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              [9099, 8080, 9000].contains(port) else { throw IdentityIssue.unavailable }
        if ProcessInfo.processInfo.environment["NEXUS_TEST_ISOLATED_MODERATION"] == "1" {
            parts.port = [9099: 9198, 8080: 8188, 9000: 9190][port]
        }
        return try #require(parts.url)
    }

    // A test player gets the same session isolation as a real account. Shared
    // URLSession storage must not mix a staff read with a player's denial.
    nonisolated private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 12
        return config
    }

    @MainActor private final class Connection {
        let session = URLSession(configuration: ModerationLoopback.configuration(),
                                 delegate: RefuseRedirects(), delegateQueue: nil)
        deinit { session.invalidateAndCancel() }
    }

    private static func send(_ input: URLRequest, session: URLSession) async throws -> (Data, Int) {
        let endpoint = try url(try #require(input.url))
        var request = input
        request.url = endpoint
        do {
            let (data, response) = try await session.data(for: request)
            let http = try #require(response as? HTTPURLResponse)
            try #require(http.url == endpoint)
            return (data, http.statusCode)
        } catch {
            // Only the stage and numeric transport error, never the path,
            // URL, identity, request headers or body.
            let service = switch endpoint.port {
            case 9099, 9198: "auth"
            case 9000, 9190: "presence"
            default: endpoint.path.hasSuffix("/audit/decision") ? "appeal-audit" : "store"
            }
            let operation = endpoint.path.hasSuffix(":commit") ? "commit" :
                endpoint.path.hasSuffix(":runQuery") ? "query" :
                request.httpMethod == "GET" ? "read" : "other"
            print("MODERATION_TRANSPORT \(service) \(operation) code=\((error as NSError).code)")
            throw error
        }
    }

    static func isolatedRequest(_ input: URLRequest) async throws -> (Data, Int) {
        let connection = Connection()
        defer { withExtendedLifetime(connection) {} }
        return try await send(input, session: connection.session)
    }

    static func client() -> FirebaseIdentityService {
        #if os(Windows)
        // Keep FoundationNetworking loopback transfers independent, including
        // the read that reconciles a rejected or already committed decision.
        // Never replay a write, retry a denial, or share another user's session.
        return FirebaseIdentityService(configuration: .emulator) { input in
            try await isolatedRequest(input)
        }
        #else
        let connection = Connection()
        return FirebaseIdentityService(configuration: .emulator) { input in
            try await send(input, session: connection.session)
        }
        #endif
    }

    static func settled(_ cases: FirebaseCaseService, id: UUID, pending: String) async throws -> ConnectedCase {
        var receipt = try await cases.record(.reports, id: id.uuidString)
        for _ in 0..<60 where receipt.status == pending {
            try await Task.sleep(for: .milliseconds(250))
            receipt = try await cases.record(.reports, id: id.uuidString)
        }
        return receipt
    }

    static func registration(moderator: Bool = false) async throws -> (FirebaseIdentityService, String, String) {
        let account = client()
        let email = "mod-flow-\(UUID())@example.test", password = UUID().uuidString
        let actor = try await account.register(email: email, password: password)
        if moderator {
            let endpoint = URL(string: "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/projects/demo-nexus/accounts:update")!
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer owner", forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["localId": actor.userID, "customAttributes": #"{"moderator":true}"#])
            let (_, status) = try await isolatedRequest(request)
            try #require(status == 200)
            _ = try await account.signIn(email: email, password: password)
        }
        return (account, email, password)
    }
}
