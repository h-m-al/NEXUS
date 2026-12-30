import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

nonisolated enum LoungeSubscriptionState: Equatable, Sendable {
    case connecting, reconnecting, live(LoungeRoster)
}

extension FirebaseLoungeService {
    typealias StreamFactory = @Sendable (URLRequest, String, String) -> LoungeStreamConnection
    typealias Backoff = @Sendable (Int) async throws -> Void

    /// Runs until cancelled, signed out, or a permanent authorization/protocol error is reported.
    func observe(room: String,
                 open: @escaping StreamFactory = { LoungeStreamConnection.open(request: $0, uid: $1, namespace: $2) },
                 pause: @escaping Backoff = { try await Task.sleep(for: .seconds($0)) },
                 receive: @escaping @MainActor (LoungeSubscriptionState) -> Void) async throws {
        guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
        var request = URLRequest(url: try endpoint(room: room, uid: nil))
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let listening = Task { @MainActor in
            var delay = 1
            var forceRefresh = false
            var renewed: ContinuousClock.Instant?
            receive(.connecting)
            while true {
                try Task.checkCancellation()
                do {
                    if let squad = FirebaseSquadCatalog.squad(forRoom: room) {
                        try await FirebaseSquadMembership(account: account).waitForLoungeAccess(squad)
                    }
                    let signed = try await account.preparePresenceStream(request, refreshToken: forceRefresh)
                    forceRefresh = false
                    try Task.checkCancellation()
                    let connection = open(signed, uid, account.configuration.projectID + "-default-rtdb")
                    defer { connection.cancel() }
                    for try await roster in connection.snapshots {
                        try Task.checkCancellation()
                        receive(.live(roster))
                        delay = 1
                    }
                    try Task.checkCancellation()
                    throw LoungeStreamIssue.disconnected
                } catch LoungeStreamIssue.credentialExpired {
                    try Task.checkCancellation()
                    let now = ContinuousClock.now
                    // A genuinely renewed credential may expire again during a later hour-long session.
                    if let renewed, now - renewed < .seconds(60) { throw IdentityIssue.signInAgain }
                    renewed = now
                    forceRefresh = true
                    receive(.reconnecting)
                } catch let error where (error as? LoungeStreamIssue == .disconnected || error as? IdentityIssue == .unavailable) {
                    try Task.checkCancellation()
                    receive(.reconnecting)
                    try await pause(delay)
                    delay = min(30, delay * 2)
                }
            }
        }
        let registration = account.onSessionEnd { listening.cancel() }
        defer { account.removeSessionEndHandler(registration) }
        try await withTaskCancellationHandler { try await listening.value } onCancel: { listening.cancel() }
    }
}
