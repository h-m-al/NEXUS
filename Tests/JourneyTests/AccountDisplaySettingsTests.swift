import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import NexusDiscoveryCore

@Suite @MainActor
struct AccountDisplaySettingsTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"))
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
