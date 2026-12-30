import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import EmulatorTestSupport
@testable import NexusDiscoveryCore

@MainActor
struct AccountSecurityTests {
    @Test func onlyDisposableLocalAddressesCanRequestRemoval() {
        let candidate = "remove-\(UUID())@example.test"
        #expect(FirebaseAccountSecurity.canRemove(candidate, configuration: .emulator))
        for address in ["", "player@example.test", "remove-abc@example.test",
                        candidate + ".invalid", candidate + "\n", "remove-adequate@elsewhere.test"] {
            #expect(!FirebaseAccountSecurity.canRemove(address, configuration: .emulator))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_MEDIA"] == "1" &&
                        ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func deleteDisposableIdentityRequiresItsOwnPasswordAndEndsOnlyItsOwnSession() async throws {
        let a = FirebaseIdentityService(configuration: .emulator)
        let b = FirebaseIdentityService(configuration: .emulator)
        let address = "remove-\(UUID())@example.test", password = UUID().uuidString
        let second = "remove-\(UUID())@example.test", secret = UUID().uuidString
        let actor = try await a.register(email: address, password: password)
        let other = try await b.register(email: second, password: secret)
        let security = FirebaseAccountSecurity(account: a)
        await #expect(throws: IdentityIssue.invalidCredentials) {
            try await security.perform(.removeEmulatorAccount, email: second, password: secret)
        }
        await #expect(throws: IdentityIssue.invalidCredentials) {
            try await security.perform(.removeEmulatorAccount, email: address, password: UUID().uuidString)
        }
        #expect(a.identity == actor && b.identity == other)
        let result = try await security.perform(.removeEmulatorAccount, email: address, password: password)
        #expect(result == .removed)
        #expect(a.identity == nil && b.identity == other)
        await #expect(throws: IdentityIssue.invalidCredentials) { try await a.signIn(email: address, password: password) }
        #expect(try await b.signIn(email: second, password: secret) == other)
    }

    @Test func accountChangeRequiresSession() async {
        let service = FirebaseAccountSecurity(account: FirebaseIdentityService())
        await #expect(throws: IdentityIssue.signInAgain) {
            try await service.perform(.check, email: "", password: "")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func verifiedAddressAndRecoveryAreTiedToTheAuthenticatedAccount() async throws {
        let email = "verify-\(UUID())@example.test", secret = UUID().uuidString
        let next = UUID().uuidString, recovered = UUID().uuidString
        let other = "different-\(UUID())@example.test", otherSecret = UUID().uuidString
        let a = FirebaseIdentityService(configuration: .emulator)
        let b = FirebaseIdentityService(configuration: .emulator)
        let saved = try await a.register(email: email, password: secret)
        _ = try await b.register(email: other, password: otherSecret)
        let security = FirebaseAccountSecurity(account: a)
        await #expect(throws: IdentityIssue.invalidCredentials) {
            try await security.perform(.changePassword(next), email: other, password: otherSecret)
        }
        #expect(a.identity == saved)
        await #expect(throws: IdentityIssue.invalidCredentials) {
            try await security.perform(.sendVerification, email: email, password: otherSecret)
        }
        await #expect(throws: IdentityIssue.weakPassword) {
            try await security.perform(.changePassword("short"), email: email, password: secret)
        }
        #expect(try await security.perform(.check, email: email, password: secret) == .unverified)
        #expect(try await security.perform(.sendVerification, email: email, password: secret) == .linkRequested)
        #expect(try await security.perform(.check, email: email, password: secret) == .unverified)
        try await followEmulatorLink(email, password: nil)
        #expect(try await security.perform(.check, email: email, password: secret) == .verified)
        #expect(try await security.perform(.sendVerification, email: email, password: secret) == .verified)
        #expect(try await security.perform(.changePassword(next), email: email, password: secret) == .passwordChanged)
        #expect(a.identity == nil)
        await #expect(throws: IdentityIssue.invalidCredentials) { try await a.signIn(email: email, password: secret) }
        #expect(try await a.signIn(email: email, password: next) == saved)
        a.signOut()
        try await a.requestPasswordReset(email: email)
        try await followEmulatorLink(email, password: recovered)
        await #expect(throws: IdentityIssue.invalidCredentials) { try await a.signIn(email: email, password: next) }
        #expect(try await a.signIn(email: email, password: recovered) == saved)
        _ = try await b.signIn(email: other, password: otherSecret)
    }

    /// Only the disposable local emulator exposes mail. Never open the returned
    /// link or print the code. Submit the action to the fixed loopback service.
    private func followEmulatorLink(_ email: String, password: String?) async throws {
        struct Mail: Decodable {
            struct Link: Decodable { let email: String; let oobCode: String; let requestType: String }
            let oobCodes: [Link]
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let mailbox = URL(string: "http://127.0.0.1:9099/emulator/v1/projects/demo-nexus/oobCodes")!
        let (bytes, response) = try await session.data(from: mailbox)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw IdentityIssue.unavailable }
        let type = password == nil ? "VERIFY_EMAIL" : "PASSWORD_RESET"
        let mail = try JSONDecoder().decode(Mail.self, from: bytes)
        guard let link = mail.oobCodes.first(where: { $0.email.caseInsensitiveCompare(email) == .orderedSame && $0.requestType == type }) else {
            throw CaseServiceIssue.invalidInput("Missing matching emulator link for " + type)
        }
        var fields = ["oobCode": link.oobCode]
        if let password { fields["newPassword"] = password }
        let method = password == nil ? "update" : "resetPassword"
        var request = URLRequest(url: FirebaseConfiguration.emulator.identityURL(method: method))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: fields)
        let (_, result) = try await session.data(for: request)
        guard (result as? HTTPURLResponse)?.statusCode == 200 else {
            throw CaseServiceIssue.invalidInput("Emulator link was rejected for " + type)
        }
        let (_, repeated) = try await session.data(for: request)
        #expect((repeated as? HTTPURLResponse)?.statusCode == 400)
    }
}
