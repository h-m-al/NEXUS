import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif
#if canImport(SwiftUI)
import Observation
#endif

nonisolated enum DemoRole: String, CaseIterable, Identifiable {
    case player, coach, admin

    var id: Self { self }
    var title: String { rawValue.capitalized }
}

nonisolated enum DemoAccessMode: String, CaseIterable, Identifiable {
    case login = "Sign in"
    case register = "Register"
    var id: Self { self }
}

nonisolated enum DemoAccessValidation {
    static func message(
        mode: DemoAccessMode, email: String, password: String, confirmation: String
    ) -> String? {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "@", omittingEmptySubsequences: false)
        guard trimmed.count <= 254, !trimmed.contains(where: \.isWhitespace),
              parts.count == 2, (1...64).contains(parts[0].count),
              parts[0].allSatisfy({ $0.isLetter || $0.isNumber || ".!#$%&'*+-/=?^_`{|}~".contains($0) }),
              !parts[0].hasPrefix("."), !parts[0].hasSuffix("."), !parts[0].contains("..") else {
            return "Enter a sample email such as player@example.com."
        }
        let labels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ label in
            (1...63).contains(label.count) && !label.hasPrefix("-") && !label.hasSuffix("-") &&
            label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }) else {
            return "Include a domain in the sample email, such as example.com."
        }
        guard (8...128).contains(password.count), password.contains(where: { $0.isNumber }) else {
            return "Use a sample password of 8–128 characters including a number."
        }
        if mode == .register && confirmation != password {
            return "Enter the same sample password in both fields."
        }
        return nil
    }
}

// This boundary controls the offline role walkthrough. A future identity provider
// must supply trusted identities and roles from a server.
@MainActor
protocol DemoSessionService {
    func restoredRole() throws -> DemoRole?
    func begin(_ role: DemoRole)
    func end()
}

@MainActor
struct LocalDemoSessionService: DemoSessionService {
    private let defaults: UserDefaults
    private let key = NexusFiles.demoKey("nexus.demo.session.role.v1")

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func restoredRole() throws -> DemoRole? {
        guard let stored = defaults.object(forKey: key) else { return nil }
        guard let raw = stored as? String, let role = DemoRole(rawValue: raw) else {
            throw CocoaError(.coderReadCorrupt)
        }
        return role
    }

    func begin(_ role: DemoRole) {
        defaults.set(role.rawValue, forKey: key)
    }

    func end() {
        defaults.removeObject(forKey: key)
    }
}

#if canImport(SwiftUI)
@Observable
#endif
@MainActor
final class DemoSessionViewModel {
    private let service: any DemoSessionService
    private(set) var role: DemoRole?
    var message: String?

    init(service: (any DemoSessionService)? = nil) {
        self.service = service ?? LocalDemoSessionService()
        do {
            role = try self.service.restoredRole()
        } catch {
            self.service.end()
            message = "The saved demo role could not be read. Start a new demo session below."
        }
    }

    @discardableResult
    func enter(
        mode: DemoAccessMode, email: String, password: String,
        confirmation: String, selectedRole: DemoRole
    ) -> Bool {
        message = DemoAccessValidation.message(
            mode: mode, email: email, password: password, confirmation: confirmation
        )
        guard message == nil else { return false }
        activate(selectedRole)
        return true
    }

    func switchRole(to newRole: DemoRole) {
        guard let role, role != newRole else { return }
        activate(newRole)
    }

    private func activate(_ selected: DemoRole) {
        service.begin(selected)
        role = selected
        message = nil
    }

    func signOut() {
        service.end()
        role = nil
        message = nil
    }
}
