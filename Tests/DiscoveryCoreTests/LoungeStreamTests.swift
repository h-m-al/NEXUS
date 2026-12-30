import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import NexusDiscoveryCore

@Suite
struct LoungeEventTests {
    @Test func eventFramingSurvivesEveryByteSplitIncludingUnicodeAndCRLF() throws {
        let data = Data("\u{FEFF}:padding\r\nevent: put\r\ndata: {\"path\":\"/\",\r\ndata: \"data\":{\"أهلاً\":true}}\r\n\r\n".utf8)
        var decoder = LoungeEventDecoder()
        var result = [LoungeEventDecoder.Frame]()
        for byte in data { try decoder.append(Data([byte])) { result.append($0) } }
        #expect(result.count == 1)
        let record = try #require(result.first)
        var reducer = LoungeRosterReducer(currentUser: "أهلاً")
        let roster = try #require(try reducer.apply(record))
        #expect(roster.joined && roster.members == ["أهلاً"])
    }

    @Test func wholeRootPatchSingleMemberPutAndNullProduceCompleteSnapshots() throws {
        var reducer = LoungeRosterReducer(currentUser: "me")
        func frame(_ event: String, _ json: String) -> LoungeEventDecoder.Frame { .init(name: event, data: Data(json.utf8)) }
        #expect(try reducer.apply(frame("keep-alive", "null")) == nil)
        #expect(try reducer.apply(frame("put", #"{"path":"/","data":{"old":true,"me":true}}"#))?.members == ["old", "me"])
        #expect(try reducer.apply(frame("patch", #"{"path":"/","data":{"old":null,"new":true}}"#))?.members == ["me", "new"])
        #expect(try reducer.apply(frame("put", #"{"path":"/me","data":null}"#))?.joined == false)
        #expect(try reducer.apply(frame("put", #"{"path":"/more","data":true}"#))?.members == ["new", "more"])
        #expect(try reducer.apply(frame("put", #"{"path":"/","data":null}"#))?.members.isEmpty == true)
    }

    @Test func incompleteOrMalformedSnapshotsAndTerminalEventsAreHandledExplicitly() throws {
        func frame(_ event: String, _ value: String) -> LoungeEventDecoder.Frame { .init(name: event, data: Data(value.utf8)) }
        var reducer = LoungeRosterReducer(currentUser: "me")
        #expect(throws: LoungeStreamIssue.invalidEvent) { try reducer.apply(frame("patch", #"{"path":"/","data":{"x":true}}"#)) }
        _ = try reducer.apply(frame("put", #"{"path":"/","data":null}"#))
        for payload in [#"{"path":"/children/nested","data":true}"#, #"{"path":"/x","data":false}"#, #"{"path":"/","data":"secret"}"#] {
            #expect(throws: LoungeStreamIssue.invalidEvent) { try reducer.apply(frame("put", payload)) }
        }
        #expect(throws: LoungeStreamIssue.denied) { try reducer.apply(frame("cancel", #""Permission denied.""#)) }
        #expect(throws: LoungeStreamIssue.tooLarge) { try reducer.apply(frame("cancel", #""The specified payload is too large""#)) }
        #expect(throws: LoungeStreamIssue.credentialExpired) { try reducer.apply(frame("auth_revoked", #""expired""#)) }
    }

    @Test func eventAndRosterLimitsRejectUnsafeSizes() throws {
        var decoder = LoungeEventDecoder(limit: 9)
        #expect(throws: LoungeStreamIssue.tooLarge) { try decoder.append(Data("data:123456".utf8)) { _ in } }
        var reducer = LoungeRosterReducer(currentUser: "me")
        let many = Dictionary(uniqueKeysWithValues: (0...4096).map { ("user\($0)", true) })
        let bytes = try JSONSerialization.data(withJSONObject: ["path": "/", "data": many])
        #expect(throws: LoungeStreamIssue.tooLarge) { try reducer.apply(.init(name: "put", data: bytes)) }
    }

    @Test func redirectRetainsOnlyTheOriginalCredentialRoomAndDatabase() throws {
        let initial = URLRequest(url: URL(string: "https://team-default-rtdb.firebaseio.com/loungePresence/x.json?auth=fixture")!)
        let ns = "team-default-rtdb"
        let target = URL(string: "https://s-usc1a-example.firebaseio.com/loungePresence/x.json?ns=team-default-rtdb&auth=unexpected")!
        let allowed = try #require(LoungeStreamRedirect.trusted(target, original: initial, namespace: ns, status: 307))
        let url = try #require(allowed.url)
        let values = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(values?.first { $0.name == "auth" }?.value == "fixture")
        #expect(LoungeStreamRedirect.trusted(target, original: initial, namespace: ns, status: 302) == nil)
        for address in ["https://outside.example.test/loungePresence/x.json?ns=team-default-rtdb",
                        "http://s-usc1a-example.firebaseio.com/loungePresence/x.json?ns=team-default-rtdb",
                        "https://s-usc1a-example.firebaseio.com/loungePresence/another.json?ns=team-default-rtdb",
                        "https://s-usc1a-example.firebaseio.com/loungePresence/x.json?ns=another-project",
                        "https://s-usc1a-example.firebaseio.com/loungePresence/x.json"] {
            #expect(LoungeStreamRedirect.trusted(URL(string: address)!, original: initial, namespace: ns, status: 307) == nil)
        }
    }
}

@Suite @MainActor
struct LoungeSubscriptionTests {
    private func account(transport: FirebaseIdentityService.Transport? = nil) async throws -> FirebaseIdentityService {
        let service = FirebaseIdentityService(transport: transport ?? { _ in
            (Data(#"{"localId":"watcher","idToken":"fixture","refreshToken":"refresh"}"#.utf8), 200)
        })
        _ = try await service.signIn(email: "watcher@example.test", password: "unused fixture")
        return service
    }

    @Test func transientDisconnectReconnectsButPermissionDenialStopsTheListener() async throws {
        let account = try await account()
        let calls = StreamAttempts()
        var states = [LoungeSubscriptionState]()
        let make: FirebaseLoungeService.StreamFactory = { _,uid,_ in
            let attempt = calls.increment()
            let channel = AsyncThrowingStream<LoungeRoster, Error>.makeStream()
            if attempt == 1 { channel.continuation.finish(throwing: LoungeStreamIssue.disconnected) }
            else {
                channel.continuation.yield(.init(members: ["watcher"], currentUser: uid))
                channel.continuation.finish(throwing: LoungeStreamIssue.denied)
            }
            return LoungeStreamConnection(snapshots: channel.stream, cancel: { channel.continuation.finish() })
        }
        do {
            try await FirebaseLoungeService(account: account).observe(room: "test", open: make, pause: { delay in
                #expect(delay == 1)
            }) { states.append($0) }
            Issue.record("A permanent permission denial must stop streaming")
        } catch { #expect(error as? LoungeStreamIssue == .denied) }
        #expect(calls.count == 2)
        #expect(states == [.connecting, .reconnecting, .live(.init(members: ["watcher"], currentUser: "watcher"))])
        #expect(account.identity?.userID == "watcher")
    }

    @Test func revokedTokenForcesOneRefreshThenASecondRevocationStops() async throws {
        var refreshes = 0
        let account = try await account { request in
            if request.url?.path.contains("securetoken.googleapis.com") == true {
                refreshes += 1
                return (Data(#"{"user_id":"watcher","id_token":"renewed","refresh_token":"refresh2","expires_in":"3600"}"#.utf8), 200)
            }
            return (Data(#"{"localId":"watcher","idToken":"original","refreshToken":"refresh"}"#.utf8), 200)
        }
        let calls = StreamAttempts()
        let make: FirebaseLoungeService.StreamFactory = { request, _, _ in
            let expected = calls.increment() == 1 ? "original" : "renewed"
            let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
            #expect(items?.first { $0.name == "auth" }?.value == expected)
            #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
            let stream = AsyncThrowingStream<LoungeRoster, Error> { $0.finish(throwing: LoungeStreamIssue.credentialExpired) }
            return LoungeStreamConnection(snapshots: stream, cancel: {})
        }
        do {
            try await FirebaseLoungeService(account: account).observe(room: "test", open: make) { _ in }
            Issue.record("Repeated token revocation must require sign-in")
        } catch { #expect(error as? IdentityIssue == .signInAgain) }
        #expect(calls.count == 2 && refreshes == 1)
    }

    @Test func simultaneousStreamAndForegroundRequestsShareTheTokenRenewal() async throws {
        let reached = AsyncStream<Void>.makeStream()
        var waiters: [CheckedContinuation<Void, Never>] = []
        var renewals = 0
        let service = try await account { request in
            if request.url?.path.contains("securetoken.googleapis.com") == true {
                renewals += 1
                await withCheckedContinuation { waiter in
                    waiters.append(waiter)
                    reached.continuation.yield(())
                }
                return (Data(#"{"user_id":"watcher","id_token":"new","refresh_token":"next","expires_in":"3600"}"#.utf8), 200)
            }
            if request.url?.path.contains("accounts:") == true {
                return (Data(#"{"localId":"watcher","idToken":"old","refreshToken":"first","expiresIn":"10"}"#.utf8), 200)
            }
            return (Data("null".utf8), 200)
        }
        let request = URLRequest(url: URL(string: "http://127.0.0.1:9000/loungePresence/test.json")!)
        let stream = Task { @MainActor in try await service.preparePresenceStream(request, refreshToken: true) }
        var first = reached.stream.makeAsyncIterator()
        _ = await first.next()
        let entered = AsyncStream<Void>.makeStream()
        let foreground = Task { @MainActor in
            entered.continuation.yield(())
            return try await service.authorizedPresence(request)
        }
        var second = entered.stream.makeAsyncIterator()
        _ = await second.next()
        for waiter in waiters { waiter.resume() }
        let signed = try await stream.value
        let (_,status) = try await foreground.value
        #expect(renewals == 1 && status == 200)
        #expect(signed.url?.absoluteString.contains("auth=new") == true)
    }

    @Test func invalidRoomAndSignedOutSessionNeverOpenNetworkStream() async throws {
        let account = try await account()
        let calls = StreamAttempts()
        let make: FirebaseLoungeService.StreamFactory = { _,_,_ in
            _ = calls.increment()
            return LoungeStreamConnection(snapshots: AsyncThrowingStream { $0.finish(throwing: LoungeStreamIssue.denied) }, cancel: {})
        }
        await #expect(throws: CaseServiceIssue.self) { try await FirebaseLoungeService(account: account).observe(room: "wrong/room", open: make) { _ in } }
        account.signOut()
        await #expect(throws: IdentityIssue.signInAgain) { try await FirebaseLoungeService(account: account).observe(room: "test", open: make) { _ in } }
        #expect(calls.count == 0)
    }
}

/// The stream factory is Sendable and can run on a URLSession callback thread.
nonisolated private final class StreamAttempts: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func increment() -> Int { lock.withLock { value += 1; return value } }
}
