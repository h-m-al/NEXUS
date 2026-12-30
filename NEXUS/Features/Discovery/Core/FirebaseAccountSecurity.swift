import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Sensitive changes use a fresh proof of the current user's identity. These
/// credentials never replace the session held by the workspace or Keychain.
@MainActor
struct FirebaseAccountSecurity {
    enum Action { case check, sendVerification, changePassword(String), removeEmulatorAccount }
    enum Result: Equatable { case verified, unverified, linkRequested, passwordChanged, removed, removalPending }

    static func canRemove(_ address: String, configuration: FirebaseConfiguration) -> Bool {
        guard configuration == .emulator else { return false }
        return address.lowercased().range(of: #"^remove-[a-z0-9-]{8,60}@example\.test\z"#, options: .regularExpression) != nil
    }

    let account: FirebaseIdentityService

    func perform(_ action: Action, email: String, password: String) async throws -> Result {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, !password.isEmpty else { throw IdentityIssue.invalidCredentials }
        if case .removeEmulatorAccount = action, !Self.canRemove(address, configuration: account.configuration) {
            throw CaseServiceIssue.invalidInput("Removal is limited to a disposable account on the local emulator.")
        }
        if case .changePassword(let replacement) = action {
            guard replacement.count >= 6 else { throw IdentityIssue.weakPassword }
            guard replacement != password else { throw CaseServiceIssue.invalidInput("Choose a different password.") }
        }
        var invalidated = false
        let watch = account.onSessionEnd { invalidated = true }
        defer { account.removeSessionEndHandler(watch) }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        let session = URLSession(configuration: config, delegate: RejectSecurityRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        func post(_ method: String, _ fields: [String: Any]) async throws -> Data {
            try Task.checkCancellation()
            guard !invalidated, account.identity?.userID == uid else { throw IdentityIssue.signInAgain }
            // FirebaseConfiguration supplies only the fixed Identity Toolkit origin
            // or the loopback Auth emulator. No URL is derived from user input.
            var request = account.configuration.identityRequest(method: method)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: fields)
            let data: Data, response: URLResponse
            do { (data, response) = try await session.data(for: request) }
            catch { try Task.checkCancellation(); throw IdentityIssue.unavailable }
            guard !invalidated, account.identity?.userID == uid else { throw IdentityIssue.signInAgain }
            guard let code = (response as? HTTPURLResponse)?.statusCode else { throw IdentityIssue.unavailable }
            if code == 200 { return data }
            struct Problem: Decodable { struct Detail: Decodable { let message: String }; let error: Detail }
            let issue = (try? JSONDecoder().decode(Problem.self, from: data))?.error.message ?? ""
            if code == 429 || issue.hasPrefix("TOO_MANY_ATTEMPTS") { throw IdentityIssue.throttled }
            if issue == "USER_DISABLED" { throw IdentityIssue.accountDisabled }
            if issue.hasPrefix("WEAK_PASSWORD") { throw IdentityIssue.weakPassword }
            if code == 400 && method == "signInWithPassword" { throw IdentityIssue.invalidCredentials }
            throw IdentityIssue.unavailable
        }

        struct Proof: Decodable { let localId: String; let idToken: String }
        let fresh = try await post("signInWithPassword", ["email": address, "password": password, "returnSecureToken": true])
        guard let proof = try? JSONDecoder().decode(Proof.self, from: fresh), !proof.idToken.isEmpty else {
            throw IdentityIssue.badResponse
        }
        guard proof.localId == uid else { throw IdentityIssue.invalidCredentials }
        switch action {
        case .removeEmulatorAccount:
            // An isolated listener can only operate on demo-nexus. Never derive a removal
            // route from a custom media URL or hand the current password to this worker.
            guard account.configuration == .emulator, !invalidated, account.identity?.userID == uid else {
                throw IdentityIssue.signInAgain
            }
            try Task.checkCancellation()
            var request = URLRequest(url: URL(string: "http://127.0.0.1:8787/account/removal")!)
            request.httpMethod = "POST"
            request.setValue("Bearer " + proof.idToken, forHTTPHeaderField: "Authorization")
            request.setValue(uid, forHTTPHeaderField: "X-Nexus-Viewer")
            request.setValue("DELETE", forHTTPHeaderField: "X-Nexus-Confirm")
            request.timeoutInterval = 45
            let response: URLResponse
            do { (_, response) = try await session.data(for: request) }
            catch { throw CaseServiceIssue.invalidInput("No deletion receipt arrived. Check the local worker before trying again.") }
            guard !invalidated, account.identity?.userID == uid else { throw IdentityIssue.signInAgain }
            guard let status = (response as? HTTPURLResponse)?.statusCode, status == 204 || status == 202 else {
                throw CaseServiceIssue.invalidInput("Deletion wasn’t confirmed. Check the local emulator and confirm your identity again.")
            }
            account.signOut()
            return status == 204 ? .removed : .removalPending
        case .changePassword(let replacement):
            struct Updated: Decodable { let localId: String }
            let response = try await post("update", ["idToken": proof.idToken, "password": replacement, "returnSecureToken": false])
            guard (try? JSONDecoder().decode(Updated.self, from: response))?.localId == uid else {
                throw IdentityIssue.badResponse
            }
            account.signOut()
            return .passwordChanged
        case .check, .sendVerification:
            struct Lookup: Decodable {
                struct User: Decodable { let localId: String; let email: String; let emailVerified: Bool? }
                let users: [User]
            }
            let lookup = try await post("lookup", ["idToken": proof.idToken])
            guard let users = try? JSONDecoder().decode(Lookup.self, from: lookup).users, users.count == 1,
                  let user = users.first, user.localId == uid,
                  user.email.caseInsensitiveCompare(address) == .orderedSame else { throw IdentityIssue.badResponse }
            if user.emailVerified == true { return .verified }
            if case .check = action { return .unverified }
            struct Request: Decodable { let email: String }
            let sent = try await post("sendOobCode", ["requestType": "VERIFY_EMAIL", "idToken": proof.idToken])
            guard let result = try? JSONDecoder().decode(Request.self, from: sent),
                  result.email.caseInsensitiveCompare(user.email) == .orderedSame else { throw IdentityIssue.badResponse }
            return .linkRequested
        }
    }
}

nonisolated private final class RejectSecurityRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
