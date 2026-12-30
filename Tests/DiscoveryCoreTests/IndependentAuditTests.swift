import Foundation
import Testing
@testable import NexusDiscoveryCore

@Suite @MainActor
struct IndependentAuditDiscovery {
    @Test func demoChecksPasswordFormatButDoesNotAuthenticateIdentity() throws {
        let suite = "NEXUS-Audit-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let vm = DemoSessionViewModel(service: LocalDemoSessionService(defaults: defaults))
        #expect(vm.enter(mode: .register, email: "player@example.com", password: "Sample123", confirmation: "Sample123", selectedRole: .player))
        vm.signOut()
        // Expected demo behavior: no identity database; a different valid-format password also enters.
        #expect(vm.enter(mode: .login, email: "player@example.com", password: "Different456", confirmation: "", selectedRole: .player))
        #expect(vm.role == .player)
        #expect(defaults.string(forKey: "nexus.demo.session.role.v1") == "player")
    }
}
