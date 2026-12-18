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
    private(set) var access = ConnectedAccountAccess.checking
    private var accessRequest = UUID()
    private var sessionObserver: UUID?
    private var readyInbox: String?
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
        return try await prepareWorkspace(for: identity)
    }

    func restoreAccount() async throws -> String? {
        guard let identity = try await account.restoreSession() else { return nil }
        return try await prepareWorkspace(for: identity)
    }

    func refreshAccountAccess(retryInbox: Bool = true) async {
        guard let uid = account.identity?.userID else {
            if identity != nil { endSession() }
            return
        }
        let attempt = UUID()
        accessRequest = attempt
        do {
            let verified = try await FirebaseAccountAccess(account: account).current()
            guard accessRequest == attempt, account.identity?.userID == uid else { return }
            access = verified
            if retryInbox, verified == .available, let identity = account.identity {
                _ = try await enableInbox(for: identity)
            }
        } catch is CancellationError { }
        catch CaseServiceIssue.denied {
            guard accessRequest == attempt, account.identity?.userID == uid else { return }
            do { try await account.verifyCurrentAccount() }
            catch IdentityIssue.accountDisabled {
                guard accessRequest == attempt else { return }
                endSession()
                notice = IdentityIssue.accountDisabled.localizedDescription
                failed = true
                return
            } catch { }
            if accessRequest == attempt { access = .unavailable }
        }
        catch {
            guard accessRequest == attempt else { return }
            if account.identity == nil { endSession(); return }
            guard account.identity?.userID == uid else { return }
            if case .suspended = access { return }
            access = .unavailable
        }
    }

    private func prepareWorkspace(for identity: ExternalIdentity) async throws -> String? {
        access = .checking
        await refreshAccountAccess(retryInbox: false)
        guard account.identity?.userID == identity.userID else { throw IdentityIssue.signInAgain }
        guard access == .available else { return nil }
        return try await enableInbox(for: identity)
    }

    private func enableInbox(for identity: ExternalIdentity) async throws -> String? {
        if readyInbox == identity.userID { return nil }
        do {
            try await FirebaseDirectMessages(account: account, viewer: identity.userID).openInbox()
            guard account.identity?.userID == identity.userID else { throw IdentityIssue.signInAgain }
            readyInbox = identity.userID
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
                    observeSessionIfNeeded()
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

    // A reader in an independent sheet or a live subscription can invalidate
    // the same token without going through perform(_:).
    private func observeSessionIfNeeded() {
        guard identity != nil, sessionObserver == nil else { return }
        sessionObserver = account.onSessionInvalidated { [weak self] reason in
            guard let self else { return }
            self.sessionObserver = nil
            self.clearWorkspace()
            self.notice = reason.localizedDescription
            self.failed = true
        }
    }

    func endSession() {
        // Other listeners may finish cancelling after the identity callback.
        // Keep the original reason until the player starts another sign-in.
        if account.identity == nil && identity == nil && failed && !busy { return }
        if let sessionObserver { account.removeSessionEndHandler(sessionObserver) }
        sessionObserver = nil
        if account.identity != nil { account.signOut() }
        clearWorkspace()
    }

    private func clearWorkspace() {
        accessRequest = UUID()
        readyInbox = nil
        access = .checking
        generation = UUID()
        request?.cancel()
        request = nil
        identity = nil
        busy = false
        clearMessage()
    }
}
