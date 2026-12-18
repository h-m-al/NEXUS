import Foundation
import Testing
@testable import NexusDiscoveryCore

@Suite @MainActor
struct FirebaseSessionRecoveryTests {
    final class Store: FirebaseSessionStore {
        var value: SavedFirebaseSession?
        func load() -> SavedFirebaseSession? { value }
        func save(_ session: SavedFirebaseSession) { value = session }
        func clear() { value = nil }
    }

    @Test func restoreChecksTheServerAndRotatesTheSavedCredentialBeforeExposingIdentity() async throws {
        let store = Store()
        let original = FirebaseIdentityService(sessionStore: store) { _ in
            (Data(#"{"localId":"player","idToken":"test-id","refreshToken":"first"}"#.utf8), 200)
        }
        _ = try await original.signIn(email: "tester@example.test", password: "local-password")
        #expect(store.value == .init(uid: "player", refreshToken: "first"))
        var requests = 0
        let fresh = FirebaseIdentityService(sessionStore: store) { request in
            requests += 1
            #expect(request.url?.host == "127.0.0.1")
            #expect(request.url?.path.hasSuffix("/securetoken.googleapis.com/v1/token") == true)
            #expect(String(decoding: request.httpBody ?? Data(), as: UTF8.self) == "grant_type=refresh_token&refresh_token=first")
            if requests == 1 { return (Data(), 503) }
            let reply = #"{"user_id":"player","id_token":"test-restored","refresh_token":"second","expires_in":"3600"}"#
            return (Data(reply.utf8), 200)
        }
        await #expect(throws: IdentityIssue.unavailable) { try await fresh.restoreSession() }
        #expect(fresh.identity == nil)
        #expect(store.value?.refreshToken == "first")
        #expect(try await fresh.restoreSession()?.userID == "player")
        #expect(store.value?.refreshToken == "second")
        fresh.signOut()
        #expect(try await fresh.restoreSession() == nil && store.value == nil)
        #expect(requests == 2)
    }

    @Test func revokedAndMismatchedCredentialsCannotRestoreAnAccount() async throws {
        for status in [400, 200] {
            let store = Store()
            store.value = .init(uid: "player", refreshToken: "local-fixture")
            let client = FirebaseIdentityService(sessionStore: store) { _ in
                (Data(#"{"user_id":"other","id_token":"wrong","refresh_token":"other","expires_in":"3600"}"#.utf8), status)
            }
            await #expect(throws: IdentityIssue.signInAgain) { try await client.restoreSession() }
            #expect(client.identity == nil && store.value == nil)
        }
    }

    @Test func anotherWindowCanReplaceTheSavedAccountWhileRestoreIsInFlight() async throws {
        let store = Store()
        store.value = .init(uid: "old", refreshToken: "old-refresh")
        let newSession = SavedFirebaseSession(uid: "new", refreshToken: "new-refresh")
        let oldWindow = FirebaseIdentityService(sessionStore: store) { _ in
            store.value = newSession
            return (Data(), 401)
        }
        await #expect(throws: CancellationError.self) { try await oldWindow.restoreSession() }
        #expect(store.value == newSession && oldWindow.identity == nil)
    }

    @Test func signingOutDuringRestorePreventsALateResponseFromReactivatingIt() async throws {
        let store = Store()
        store.value = .init(uid: "player", refreshToken: "one")
        var client: FirebaseIdentityService!
        client = FirebaseIdentityService(sessionStore: store) { _ in
            client.signOut()
            return (Data(#"{"user_id":"player","id_token":"late","refresh_token":"later","expires_in":"3600"}"#.utf8), 200)
        }
        defer { client = nil }
        await #expect(throws: CancellationError.self) { try await client.restoreSession() }
        #expect(store.value == nil && client.identity == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"))
    func freshClientRestoresAnActualEmulatorSessionAndSignOutSurvivesAnotherLaunch() async throws {
        let store = Store()
        let login = FirebaseIdentityService(configuration: .emulator, sessionStore: store)
        let identity = try await login.register(email: "restore-\(UUID())@example.test", password: UUID().uuidString)
        let restarted = FirebaseIdentityService(configuration: .emulator, sessionStore: store)
        #expect(try await FirebaseWorkspaceModel(account: restarted).restoreAccount() == nil)
        #expect(restarted.identity == identity)
        let visitor = FirebaseIdentityService(configuration: .emulator)
        _ = try await FirebaseWorkspaceModel(account: visitor)
            .enterAccount(email: "restore-peer-\(UUID())@example.test", password: UUID().uuidString, registering: true)
        let visitorID = try #require(visitor.identity?.userID)
        let outbox = FirebaseDirectMessages(account: visitor, viewer: visitorID)
        try await outbox.send(id: UUID(), to: identity.userID, body: "Welcome back.")
        let prefs = FirebasePrivatePreferences(account: restarted)
        #expect(try await prefs.load().uid == identity.userID)
        restarted.signOut()
        let again = FirebaseIdentityService(configuration: .emulator, sessionStore: store)
        #expect(try await again.restoreSession() == nil)
    }
}
