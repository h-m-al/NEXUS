import Foundation
#if canImport(SwiftUI)
import Observation
#endif

#if canImport(SwiftUI)
@Observable
#endif
@MainActor
final class FirebaseWorkspaceModel {
    let account: FirebaseIdentityService
    var cases: FirebaseCaseService { FirebaseCaseService(account: account) }
    var bookings: FirebaseBookingService { FirebaseBookingService(account: account) }
    private(set) var identity: ExternalIdentity?
    private(set) var busy = false
    private(set) var notice: String?
    private(set) var failed = false
    private var request: Task<Void, Never>?
    private var generation = UUID()

    init(account: FirebaseIdentityService) { self.account = account }

    func enterAccount(email: String, password: String, registering: Bool) async throws -> String? {
        let identity = registering
            ? try await account.register(email: email, password: password)
            : try await account.signIn(email: email, password: password)
        return try await enableInbox(for: identity)
    }

    func restoreAccount() async throws -> String? {
        guard let identity = try await account.restoreSession() else { return nil }
        return try await enableInbox(for: identity)
    }

    private func enableInbox(for identity: ExternalIdentity) async throws -> String? {
        do {
            try await FirebaseDirectMessages(account: account, viewer: identity.userID).openInbox()
            return nil
        } catch is CancellationError { throw CancellationError() }
        catch IdentityIssue.signInAgain { throw IdentityIssue.signInAgain }
        catch {
            return "Your account is signed in. Open Inbox to retry message setup."
        }
    }

    @discardableResult
    func perform(_ work: @escaping @MainActor () async throws -> String?) -> Task<Void, Never>? {
        guard !busy else { return nil }
        busy = true
        notice = nil
        failed = false
        let current = generation
        let task = Task { @MainActor in
            defer {
                if generation == current {
                    identity = account.identity
                    busy = false
                    request = nil
                }
            }
            do {
                let result = try await work()
                if generation == current { notice = result }
            } catch is CancellationError { }
            catch {
                if generation == current { notice = error.localizedDescription; failed = true }
            }
        }
        request = task
        return task
    }

    func clearMessage() { notice = nil; failed = false }

    func endSession() {
        generation = UUID()
        request?.cancel()
        request = nil
        account.signOut()
        identity = nil
        busy = false
        clearMessage()
    }
}
