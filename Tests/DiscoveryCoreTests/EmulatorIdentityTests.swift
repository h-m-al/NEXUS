import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import NexusDiscoveryCore

@Suite @MainActor
struct EmulatorIdentityTests {
    @Test func successfulLoginUsesOnlyLoopbackAndSessionEnds() async throws {
        var requests: [URLRequest] = []
        let service = EmulatorIdentityService { request in
            requests.append(request)
            return (Data(#"{"localId":"gamer","idToken":"test-fixture"}"#.utf8), 200)
        }
        let identity = try await service.signIn(email: "a@example.com", password: "example7")
        #expect(identity.userID == "gamer")
        #expect(requests.first?.url?.host == "127.0.0.1")
        #expect(requests.first?.url?.path.hasSuffix("signInWithPassword") == true)
        #expect(requests.first?.httpMethod == "POST")
        service.signOut()
        #expect(service.identity == nil)
    }

    @Test func failedRegistrationNeverStartsSessionAndResetPreservesPrivacy() async throws {
        let service = EmulatorIdentityService { request in
            if request.url?.path.hasSuffix("sendOobCode") == true {
                return (Data(#"{"error":{"message":"EMAIL_NOT_FOUND"}}"#.utf8), 400)
            }
            return (Data(#"{"error":{"message":"EMAIL_EXISTS"}}"#.utf8), 400)
        }
        await #expect(throws: IdentityIssue.alreadyRegistered) {
            try await service.register(email: "a@example.com", password: "example7")
        }
        try await service.requestPasswordReset(email: "a@example.com")
        #expect(service.identity == nil)
    }

    @Test func signOutWhileRequestIsOutstandingInvalidatesItsResult() async throws {
        var service: EmulatorIdentityService!
        service = EmulatorIdentityService { _ in
            service.signOut()
            return (Data(#"{"localId":"stale","idToken":"fixture"}"#.utf8), 200)
        }
        defer { service = nil }
        await #expect(throws: CancellationError.self) { try await service.signIn(email: "a", password: "sample7") }
        #expect(service.identity == nil)
    }

    @Test func newerAuthenticationAttemptOwnsSession() async throws {
        var service: EmulatorIdentityService!
        service = EmulatorIdentityService { request in
            if request.url?.path.hasSuffix("signInWithPassword") == true {
                _ = try await service.register(email: "b", password: "sample7")
                return (Data(#"{"localId":"old","idToken":"fixture"}"#.utf8), 200)
            }
            return (Data(#"{"localId":"new","idToken":"fixture"}"#.utf8), 200)
        }
        defer { service = nil }
        await #expect(throws: CancellationError.self) { try await service.signIn(email: "a", password: "sample7") }
        #expect(service.identity?.userID == "new")
    }

    @Test func emptyIdentityOrRedirectIsRejected() async {
        let broken = EmulatorIdentityService { _ in (Data(#"{"localId":"","idToken":"token"}"#.utf8), 200) }
        await #expect(throws: IdentityIssue.badResponse) { try await broken.signIn(email: "x", password: "x") }
        let redirected = EmulatorIdentityService { _ in (Data(), 302) }
        await #expect(throws: IdentityIssue.unavailable) { try await redirected.signIn(email: "x", password: "x") }
    }
}
