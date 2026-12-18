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
              [9099, 8080, 9000].contains(port) else { throw IdentityIssue.unavailable }
        if ProcessInfo.processInfo.environment["NEXUS_TEST_ISOLATED_MODERATION"] == "1" {
            parts.port = [9099: 9198, 8080: 8188, 9000: 9190][port]
        }
        return try #require(parts.url)
    }

    static func client() -> FirebaseIdentityService {
        FirebaseIdentityService(configuration: .emulator) { input in
            var request = input
            request.url = try url(try #require(input.url))
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, try #require((response as? HTTPURLResponse)?.statusCode))
        }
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
            var request = URLRequest(url: try url(endpoint))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer owner", forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["localId": actor.userID, "customAttributes": #"{"moderator":true}"#])
            let (_, response) = try await URLSession.shared.data(for: request)
            try #require((response as? HTTPURLResponse)?.statusCode == 200)
            _ = try await account.signIn(email: email, password: password)
        }
        return (account, email, password)
    }
}
