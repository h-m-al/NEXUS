import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import EmulatorTestSupport
@testable import NexusDiscoveryCore

@Suite @MainActor
struct AccountDisplaySettingsTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func reusedClientStartsWithAccountDefaultsAndRejectsThePreviousDraft() async throws {
        let client = FirebaseIdentityService(configuration: .emulator)
        let service = FirebaseDisplaySettings(account: client)
        let email = UUID().uuidString + "@example.test", secret = UUID().uuidString
        let first = try await client.register(email: email, password: secret)
        let custom = AccountDisplaySettings(appearance: .light, reduceMotion: true, muteClips: false)
        let saved = try await service.save(custom, basedOn: service.load())
        client.signOut()
        await #expect(throws: IdentityIssue.signInAgain) { _ = try await service.load() }
        let second = try await client.register(email: UUID().uuidString + "@example.test", password: UUID().uuidString)
        let empty = try await service.load()
        #expect(first.userID != second.userID && empty.uid == second.userID)
        #expect(empty.version == nil && empty.settings == AccountDisplaySettings())
        await #expect(throws: IdentityIssue.signInAgain) { _ = try await service.save(custom, basedOn: saved) }
        #expect(try await service.load().version == nil)
        client.signOut()
        _ = try await client.signIn(email: email, password: secret)
        let restored = try await service.load()
        #expect(restored.uid == first.userID && restored.settings == custom && restored.version == saved.version)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func unsentDisplaySaveFailsAndLostResponseRequiresExactSavedSettings() async throws {
        enum Network { case offline, lost, live }
        var mode = Network.offline
        let account = FirebaseIdentityService(configuration: .emulator) { request in
            let commit = request.url?.absoluteString.hasSuffix(":commit") == true
            if commit && mode == .offline { throw URLError(.notConnectedToInternet) }
            let (bytes, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 500
            if commit && mode == .lost && status == 200 {
                mode = .live
                throw URLError(.networkConnectionLost)
            }
            return (bytes, status)
        }
        let email = UUID().uuidString + "@example.test", secret = UUID().uuidString
        _ = try await account.register(email: email, password: secret)
        let service = FirebaseDisplaySettings(account: account)
        let empty = try await service.load()
        await #expect(throws: (any Error).self) { _ = try await service.save(.init(), basedOn: empty) }
        #expect(try await service.load().version == nil)
        let chosen = AccountDisplaySettings(appearance: .system, reduceMotion: true, muteClips: false)
        mode = .lost
        let saved = try await service.save(chosen, basedOn: empty)
        #expect(mode == .live && saved.version != nil && saved.settings == chosen)
        mode = .offline
        await #expect(throws: (any Error).self) { _ = try await service.save(.init(appearance: .light), basedOn: saved) }
        account.signOut()
        _ = try await account.signIn(email: email, password: secret)
        #expect(try await service.load().settings == chosen)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func savesRestoresAndProtectsDisplayAndPlaybackSettings() async throws {
        let owner = FirebaseIdentityService(configuration: .emulator), other = FirebaseIdentityService(configuration: .emulator)
        let email = "display-\(UUID().uuidString)@example.test", password = "displayOwner-4302"
        let uid = try await owner.register(email: email, password: password).userID
        _ = try await other.register(email: "other-\(UUID().uuidString)@example.test", password: password)
        let settings = FirebaseDisplaySettings(account: owner)
        let empty = try await settings.load()
        #expect(empty.settings == AccountDisplaySettings() && empty.version == nil)
        let selected = AccountDisplaySettings(appearance: .dark, reduceMotion: true, muteClips: false)
        _ = try await settings.save(selected, basedOn: empty)
        owner.signOut()
        _ = try await owner.signIn(email: email, password: password)
        let saved = try await settings.load()
        #expect(saved.settings == selected)
        #expect(try await FirebaseDisplaySettings(account: other).load().settings == AccountDisplaySettings())
        let url = other.configuration.firestoreURL.appendingPathComponent("displaySettings/" + uid)
        #expect(try await other.authorized(URLRequest(url: url)).1 == 403)
        await #expect(throws: CaseServiceIssue.self) { _ = try await settings.save(.init(appearance: .light), basedOn: empty) }
        #expect(try await settings.save(.init(), basedOn: saved).settings == AccountDisplaySettings())
    }
}
