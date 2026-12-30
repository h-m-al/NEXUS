import Foundation
#if canImport(Security)
import Security
#endif

@MainActor
struct KeychainFirebaseSessionStore {
    private let scope: String
    private let service: String
    private let defaults: UserDefaults

    init(configuration: FirebaseConfiguration, service: String = (Bundle.main.bundleIdentifier ?? "NEXUS") + ".firebase-session.v1",
         defaults: UserDefaults = .standard) {
        scope = (configuration.isEmulator ? "emulator." : "project.") + configuration.projectID
        self.service = service
        self.defaults = defaults
    }

    // An installation must have successfully saved this session. Keychain items can outlive an app uninstall.
    var allowsRestore: Bool {
        get { defaults.bool(forKey: service + "." + scope + ".allowRestore") }
        nonmutating set {
            let key = service + "." + scope + ".allowRestore"
            if newValue { defaults.set(true, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
    }
}

#if canImport(Security)
extension KeychainFirebaseSessionStore: FirebaseSessionStore {
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: scope, kSecAttrSynchronizable as String: false]
    }

    func load() throws -> SavedFirebaseSession? {
        guard allowsRestore else { return nil }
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
        allowsRestore = true
    }

    func clear() {
        allowsRestore = false
        _ = SecItemDelete(query as CFDictionary)
    }

    nonisolated private enum StoreError: LocalizedError {
        case unavailable
        var errorDescription: String? { "Unlock your device and retry saved sign-in." }
    }
}
#endif
