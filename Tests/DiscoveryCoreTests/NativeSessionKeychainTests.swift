import Foundation
import Testing
#if canImport(Security)
import Security
#endif
@testable import NexusDiscoveryCore

@Suite @MainActor
struct NativeSessionKeychainTests {
    @Test func freshInstallAndOtherProjectsRequireTheirOwnSignIn() throws {
        let service = "nexus.test.install." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: service))
        defer { defaults.removePersistentDomain(forName: service) }
        let first = KeychainFirebaseSessionStore(configuration: .emulator, service: service, defaults: defaults)
        #expect(!first.allowsRestore)
        first.allowsRestore = true
        #expect(KeychainFirebaseSessionStore(configuration: .emulator, service: service, defaults: defaults).allowsRestore)
        let otherConfig = try #require(FirebaseConfiguration.selected(
            environment: ["NEXUS_FIREBASE_PROJECT_ID": "other-project", "NEXUS_FIREBASE_WEB_API_KEY": String(repeating: "a", count: 24)],
            allowsEmulator: false))
        #expect(!KeychainFirebaseSessionStore(configuration: otherConfig, service: service, defaults: defaults).allowsRestore)
        defaults.removePersistentDomain(forName: service)
        #expect(!first.allowsRestore)
    }

    #if canImport(Security)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_KEYCHAIN"] == "1"))
    func appleKeychainKeepsTheSessionOnThisDeviceAndRequiresThisInstallationToHaveSavedIt() throws {
        let service = "nexus.test.session." + UUID().uuidString
        let installation = try #require(UserDefaults(suiteName: service + ".first"))
        let freshInstall = try #require(UserDefaults(suiteName: service + ".second"))
        let original = KeychainFirebaseSessionStore(configuration: .emulator, service: service, defaults: installation)
        defer {
            original.clear()
            installation.removePersistentDomain(forName: service + ".first")
            freshInstall.removePersistentDomain(forName: service + ".second")
        }
        let saved = SavedFirebaseSession(uid: "test-player", refreshToken: "disposable-test-value")
        try original.save(saved)
        let restarted = KeychainFirebaseSessionStore(configuration: .emulator, service: service, defaults: installation)
        #expect(try restarted.load() == saved)
        let reinstalled = KeychainFirebaseSessionStore(configuration: .emulator, service: service, defaults: freshInstall)
        #expect(try reinstalled.load() == nil)

        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var raw: CFTypeRef?
        try #require(SecItemCopyMatching(query as CFDictionary, &raw) == errSecSuccess)
        let attributes = try #require(raw as? [String: Any])
        #expect(attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        original.clear()
        #expect(try restarted.load() == nil)
        #expect(SecItemCopyMatching(query as CFDictionary, nil) == errSecItemNotFound)
    }
    #endif
}
