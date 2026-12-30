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
    private(set) var restrictionReason: PlayerDecisionReason?
    private var accessRequest = UUID()
    private var sessionObserver: UUID?
    private var readyInbox: String?
    // Invalidate all inbox previews immediately after a confirmed clear.
    // A slower, older request must never republish that conversation.
    private(set) var inboxRevision = UUID()
    private(set) var drafts = ConversationDrafts()

    func editMessage(_ text: String, viewer: String, peer: String) {
        guard account.identity?.userID == viewer else { return }
        drafts.edit(text, viewer: viewer, peer: peer)
    }

    func deliveredMessage(id: UUID, viewer: String, peer: String) {
        guard account.identity?.userID == viewer else { return }
        drafts.delivered(id: id, viewer: viewer, peer: peer)
    }

    func conversationCleared(by viewer: String) {
        guard identity?.userID == viewer else { return }
        inboxRevision = UUID()
    }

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

    /// A disabled address gets the same neutral recovery message as an unknown one.
    /// Real transport failures and rate limits still reach the form.
    func requestReset(email: String) async throws -> String {
        do { try await account.requestPasswordReset(email: email) }
        catch IdentityIssue.accountDisabled { }
        return account.configuration.isEmulator
            ? "For an eligible account, the emulator console displays a reset link."
            : "For an eligible account, Firebase sends a reset email."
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
        // An independent reader can refresh Firebase claims without using
        // perform(). Adopt only this account’s latest verified identity.
        // Changing privileges recreates the role-specific navigation scope.
        defer {
            if accessRequest == attempt, let before = identity, before.userID == uid,
               let current = account.identity, current.userID == uid, current != before {
                identity = current
                clearMessage()
            }
        }
        do {
            let verified = try await FirebaseAccountAccess(account: account).status()
            guard accessRequest == attempt, account.identity?.userID == uid else { return }
            access = verified.access
            restrictionReason = verified.reason
            if retryInbox, verified.access == .available, let identity = account.identity {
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
        restrictionReason = nil
        access = .checking
        await refreshAccountAccess(retryInbox: false)
        guard account.identity?.userID == identity.userID else { throw IdentityIssue.signInAgain }
        guard access == .available else { return nil }
        return try await enableInbox(for: identity)
    }

    func ensureInbox(for viewer: String) async throws {
        guard let identity, identity.userID == viewer, account.identity?.userID == viewer,
              access == .available else { throw CaseServiceIssue.denied }
        if try await enableInbox(for: identity) != nil { throw IdentityIssue.unavailable }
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
            guard generation == current else { return }
            defer {
                if generation == current {
                    identity = account.identity
                    observeSessionIfNeeded()
                    busy = false
                    request = nil
                }
            }
            do {
                try Task.checkCancellation()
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

    func acknowledgePasswordChange() {
        guard account.identity == nil else { return }
        clearWorkspace()
        notice = "Your password changed. Sign in with your new password."
    }

    func acknowledgeRemoval(completed: Bool, localFilesRemoved: Bool) {
        guard account.identity == nil else { return }
        clearWorkspace()
        notice = completed ? "The disposable emulator account was deleted."
                           : "Deletion requested. The local worker still needs to finish cleanup."
        if !localFilesRemoved { notice = (notice ?? "") + " Some local files still need cleanup." }
    }

    private func clearWorkspace() {
        drafts = ConversationDrafts()
        accessRequest = UUID()
        readyInbox = nil
        inboxRevision = UUID()
        restrictionReason = nil
        access = .checking
        generation = UUID()
        request?.cancel()
        request = nil
        identity = nil
        busy = false
        clearMessage()
    }
}
