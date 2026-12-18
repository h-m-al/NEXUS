#if canImport(Security)
import Foundation
import Security

@MainActor
struct KeychainFirebaseSessionStore: FirebaseSessionStore {
    private let scope: String
    private let service: String

    init(configuration: FirebaseConfiguration) {
        scope = (configuration.isEmulator ? "emulator." : "project.") + configuration.projectID
        service = (Bundle.main.bundleIdentifier ?? "NEXUS") + ".firebase-session.v1"
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: scope, kSecAttrSynchronizable as String: false]
    }

    // This nonsecret marker also prevents restoration after a sign-out while Keychain is locked.
    private var signOutKey: String { service + "." + scope + ".signedOut" }

    func load() throws -> SavedFirebaseSession? {
        guard !UserDefaults.standard.bool(forKey: signOutKey) else { return nil }
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data else { throw StoreError.unavailable }
        guard let saved = try? JSONDecoder().decode(SavedFirebaseSession.self, from: bytes) else {
            clear()
            throw IdentityIssue.signInAgain
        }
        return saved
    }

    func save(_ session: SavedFirebaseSession) throws {
        let attributes: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(session),
                                         kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw StoreError.unavailable }
        UserDefaults.standard.removeObject(forKey: signOutKey)
    }

    func clear() {
        UserDefaults.standard.set(true, forKey: signOutKey)
        _ = SecItemDelete(query as CFDictionary)
    }

    private enum StoreError: LocalizedError {
        case unavailable
        var errorDescription: String? { "Unlock your device and retry saved sign-in." }
    }
}
#endif
