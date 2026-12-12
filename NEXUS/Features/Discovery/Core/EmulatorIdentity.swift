import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

nonisolated struct ExternalIdentity: Equatable, Sendable {
    let userID: String
}

@MainActor
protocol AccountIdentityService {
    func signIn(email: String, password: String) async throws -> ExternalIdentity
    func register(email: String, password: String) async throws -> ExternalIdentity
    func requestPasswordReset(email: String) async throws
    func signOut()
}

nonisolated enum IdentityIssue: LocalizedError, Equatable {
    case invalidCredentials, alreadyRegistered, weakPassword, throttled, unavailable, badResponse
    var errorDescription: String? {
        switch self {
        case .invalidCredentials: "Check the email and password."
        case .alreadyRegistered: "Try signing in or request a password reset."
        case .weakPassword: "Choose a longer password."
        case .throttled: "Too many requests. Try again later."
        case .unavailable: "The local authentication emulator is unavailable."
        case .badResponse: "The emulator returned an unreadable response."
        }
    }
}

nonisolated private final class LocalOnlyDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Optional identity integration for a simulator pointed at its host Mac's local Firebase Auth emulator.
@MainActor
final class EmulatorIdentityService: AccountIdentityService {
    typealias Transport = (URLRequest) async throws -> (Data, Int)
    private let transport: Transport
    private var attempt = UUID()
    private var token: String?
    private(set) var identity: ExternalIdentity?

    init(transport: Transport? = nil) {
        if let transport { self.transport = transport }
        else {
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.urlCache = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForRequest = 8
            let session = URLSession(configuration: config, delegate: LocalOnlyDelegate(), delegateQueue: nil)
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

    func signOut() {
        attempt = UUID()
        identity = nil
        token = nil
    }

    private func enter(method: String, email: String, password: String) async throws -> ExternalIdentity {
        let currentAttempt = UUID()
        attempt = currentAttempt
        let data = try await send(method, body: ["email": email, "password": password, "returnSecureToken": true])
        struct Reply: Decodable { let localId: String; let idToken: String }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
              !reply.localId.isEmpty, !reply.idToken.isEmpty else { throw IdentityIssue.badResponse }
        try Task.checkCancellation()
        guard attempt == currentAttempt else { throw CancellationError() }
        let identity = ExternalIdentity(userID: reply.localId)
        self.identity = identity
        token = reply.idToken
        return identity
    }

    private func send(_ method: String, body: [String: Any], reset: Bool = false) async throws -> Data {
        guard let url = URL(string: "http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/accounts:" + method + "?key=demo-local") else {
            throw IdentityIssue.unavailable
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data
        let status: Int
        do { (data, status) = try await transport(request) }
        catch is CancellationError { throw CancellationError() }
        catch { throw IdentityIssue.unavailable }
        try Task.checkCancellation()
        if (200..<300).contains(status) { return data }
        struct Failure: Decodable { struct Detail: Decodable { let message: String }; let error: Detail }
        let code = (try? JSONDecoder().decode(Failure.self, from: data))?.error.message ?? ""
        if reset && code == "EMAIL_NOT_FOUND" { return Data() }
        if status == 429 || code.hasPrefix("TOO_MANY_ATTEMPTS") { throw IdentityIssue.throttled }
        if code == "EMAIL_EXISTS" { throw IdentityIssue.alreadyRegistered }
        if code.hasPrefix("WEAK_PASSWORD") { throw IdentityIssue.weakPassword }
        if status == 400 { throw IdentityIssue.invalidCredentials }
        throw IdentityIssue.unavailable
    }
}
