import Foundation
import Testing
import EmulatorTestSupport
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

    @Test func throttledRestoreStaysPrivateAndAllowsAnExplicitRetry() async throws {
        for status in [400, 429] {
            let store = Store()
            let initial = SavedFirebaseSession(uid: "player", refreshToken: "fixture")
            store.value = initial
            var calls = 0
            let client = FirebaseIdentityService(sessionStore: store) { _ in
                calls += 1
                if calls == 1 {
                    return (Data(#"{"error":{"message":"TOO_MANY_ATTEMPTS_TRY_LATER"}} "#.utf8), status)
                }
                return (Data(#"{"user_id":"player","id_token":"local","refresh_token":"next","expires_in":"3600"}"#.utf8), 200)
            }
            await #expect(throws: IdentityIssue.throttled) { try await client.restoreSession() }
            #expect(client.identity == nil && store.value == initial)
            #expect(try await client.restoreSession()?.userID == "player")
            #expect(calls == 2 && store.value?.refreshToken == "next")
        }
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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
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

extension FirebaseSessionRecoveryTests {
    @Test func aBackgroundCredentialRotationDropsRemovedReviewerControls() async throws {
        let start = Date()
        var clock = start
        let role = Data(#"{"moderator":true}"#.utf8).base64EncodedString()
        let first = try JSONSerialization.data(withJSONObject:
            ["localId":"moderator","idToken":"local.\(role).fixture","refreshToken":"sample","expiresIn":"120"])
        let updated = Data(#"{"user_id":"moderator","id_token":"viewer","refresh_token":"next","expires_in":"3600"}"#.utf8)
        let status = Data(#"[{"missing":"projects/demo-nexus/databases/(default)/documents/accountBans/moderator","readTime":"2026-12-25T06:00:00Z"}]"#.utf8)
        var calls = 0
        let account = FirebaseIdentityService(configuration: .emulator, now: { clock }, transport: { request in
            calls += 1
            guard request.url?.host == "127.0.0.1" else { throw IdentityIssue.badResponse }
            if request.url?.path.contains("accounts:signIn") == true { return (first, 200) }
            if request.url?.path.hasSuffix("/v1/token") == true { return (updated, 200) }
            if request.url?.path.hasSuffix(":batchGet") == true { return (status, 200) }
            throw IdentityIssue.badResponse
        })
        _ = try await account.signIn(email: "role@example.test", password: "fixture-only")
        let model = FirebaseWorkspaceModel(account: account)
        await model.perform { "Reviewing" }?.value
        #expect(model.identity?.isReviewer == true)
        clock = start.addingTimeInterval(100)
        await model.refreshAccountAccess(retryInbox: false)
        let visible = try #require(model.identity)
        #expect(calls == 3 && visible == account.identity && !visible.isReviewer)
        #expect(model.notice == nil && model.access == .available)
        #expect(!FirebaseWorkspaceNavigation(account: visible).tabs.contains(.reports))
        await #expect(throws: CaseServiceIssue.denied) {
            _ = try await model.cases.queue(.reports)
        }
        #expect(calls == 3)
    }

    @Test func signingOutCancelsWorkThatHasNotBegun() async throws {
        let account = FirebaseIdentityService { _ in
            (Data(#"{"localId":"player","idToken":"fixture"}"#.utf8), 200)
        }
        _ = try await account.signIn(email: "test@example.test", password: "fixture-only")
        let model = FirebaseWorkspaceModel(account: account)
        await model.perform { nil }?.value
        var performed = false
        let pending = model.perform {
            performed = true
            return "Unexpected completion"
        }
        #expect(pending != nil)
        model.endSession()
        await pending?.value
        #expect(!performed && model.identity == nil && model.notice == nil && !model.busy)
    }
}
