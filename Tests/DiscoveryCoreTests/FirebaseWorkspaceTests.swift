import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import NexusDiscoveryCore

@Suite @MainActor
struct FirebaseWorkspaceTests {
    private let version = "2026-12-01T08:00:00.123456Z"
    private func json(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }

    private func token(reviewer: Bool) throws -> String {
        let claims = try json(["moderator": reviewer]).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "header.\(claims).fixture"
    }

    private func signedIn(reviewer: Bool = false, uid: String = "gamer",
                          firestore: @escaping FirebaseIdentityService.Transport) async throws -> FirebaseIdentityService {
        let signIn = try json(["localId": uid, "idToken": token(reviewer: reviewer)])
        let account = FirebaseIdentityService { request in
            if request.url?.port == 9099 { return (signIn, 200) }
            return try await firestore(request)
        }
        _ = try await account.signIn(email: "gamer@example.test", password: "fixture-only")
        return account
    }

    private func object(_ request: URLRequest) throws -> [String: Any] {
        let body = try #require(request.httpBody)
        return try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    private func report(_ id: String, owner: String = "other") -> [String: Any] {
        ["name": "projects/demo-nexus/databases/(default)/documents/moderationReports/" + id,
         "fields": ["reporterUID": owner, "subjectID": "val-retake", "reason": "spam",
                    "evidence": "Duplicate promotional post", "status": "pending"].mapValues { ["stringValue": $0] },
         "updateTime": version]
    }

    @Test func developmentConfigurationFailsClosedForIncompleteOrInjectedValues() throws {
        #expect(FirebaseConfiguration.selected(environment: [:], allowsEmulator: false) == nil)
        #expect(FirebaseConfiguration.selected(environment: [:], allowsEmulator: true) == .emulator)
        let key = String(repeating: "t", count: 38)
        for project in ["demo-test", "nexus/other", "../escape", "foo.evil", "", "x", "project#fragment"] {
            #expect(FirebaseConfiguration.selected(environment: ["NEXUS_FIREBASE_PROJECT_ID": project, "NEXUS_FIREBASE_WEB_API_KEY": key], allowsEmulator: true) == nil)
        }
        #expect(FirebaseConfiguration.selected(environment: ["NEXUS_FIREBASE_WEB_API_KEY": key], allowsEmulator: true) == nil)
        let config = try #require(FirebaseConfiguration.selected(environment: ["NEXUS_FIREBASE_PROJECT_ID": "nexus-shared",
            "NEXUS_FIREBASE_WEB_API_KEY": key], allowsEmulator: false))
        #expect(config.firestoreURL.scheme == "https" && config.firestoreURL.host == "firestore.googleapis.com")
        #expect(config.identityURL(method: "signUp").host == "identitytoolkit.googleapis.com")
        #expect(config.identityURL(method: "", refresh: true).host == "securetoken.googleapis.com")
    }

    @Test func appleClientRestrictionHeadersStayOnHostedIdentityRequests() throws {
        let hosted = try #require(FirebaseConfiguration.selected(environment: [
            "NEXUS_FIREBASE_PROJECT_ID":"studio-fixture", "NEXUS_FIREBASE_WEB_API_KEY":String(repeating:"x", count:35)
        ], allowsEmulator:false))
        let bundle = "org.example.TestApp"
        for action in ["signUp","signInWithPassword","lookup","sendOobCode","update",""] {
            let hostedRequest = hosted.identityRequest(method:action, refresh:action.isEmpty, bundleIdentifier:bundle)
            #expect(hostedRequest.value(forHTTPHeaderField:"X-Ios-Bundle-Identifier") == bundle)
            #expect(hostedRequest.httpMethod == "POST")
            #expect(hostedRequest.url?.host == (action.isEmpty ? "securetoken.googleapis.com" : "identitytoolkit.googleapis.com"))
            let local = FirebaseConfiguration.emulator.identityRequest(method:action, refresh:action.isEmpty, bundleIdentifier:bundle)
            #expect(local.value(forHTTPHeaderField:"X-Ios-Bundle-Identifier") == nil)
        }
        #expect(hosted.identityRequest(method:"lookup", bundleIdentifier:nil).value(forHTTPHeaderField:"X-Ios-Bundle-Identifier") == nil)
    }

    @Test func highlightMediaSettingKeepsDemoEmulatorAndFirebaseDefaults() throws {
        let setting = "NEXUS_HIGHLIGHT_MEDIA_URL"
        let mediaOnly = [setting: "https://media.example.test/clips"]
        #expect(FirebaseConfiguration.selected(environment: mediaOnly, allowsEmulator: false) == nil)
        let local = try #require(FirebaseConfiguration.selected(environment: mediaOnly, allowsEmulator: true))
        #expect(local == .emulator)
        #expect(local.highlightMediaBaseURL.absoluteString == "http://127.0.0.1:8787")

        var settings = ["NEXUS_FIREBASE_PROJECT_ID": "nexus-shared", "NEXUS_FIREBASE_WEB_API_KEY": String(repeating: "t", count: 38)]
        let hosted = try #require(FirebaseConfiguration.selected(environment: settings, allowsEmulator: false))
        #expect(hosted.highlightMediaBaseURL.absoluteString == "https://us-central1-nexus-shared.cloudfunctions.net/highlightMedia")
        settings[setting] = ""
        #expect(FirebaseConfiguration.selected(environment: settings, allowsEmulator: true) == hosted)
    }

    @Test func highlightMediaSettingRejectsUnsafeOverridesWithoutFallingBack() {
        for address in ["http://media.example.test", "http://127.0.0.1:8787", "https://", "https:///clips",
                        "https://user:pass@media.example.test", "https://media.example.test/clips?key=value",
                        "https://media.example.test/#fragment", "https://media.example.test:65536",
                        "https://media.example.test/../clips", "https://media.example.test/%2e%2e",
                        "https://media.example.test//clips", "https://media.example.test/\n"] {
            let settings = ["NEXUS_FIREBASE_PROJECT_ID": "nexus-shared", "NEXUS_FIREBASE_WEB_API_KEY": String(repeating: "t", count: 38),
                            "NEXUS_HIGHLIGHT_MEDIA_URL": address]
            #expect(FirebaseConfiguration.selected(environment: settings, allowsEmulator: true) == nil)
        }
    }

    private var clipFixture: Data { Data([0, 0, 0, 16, 102, 116, 121, 112, 105, 115, 111, 109, 0, 0, 0, 0]) }

    private func renderFixture() throws -> FirebaseConfiguration {
        let settings = ["NEXUS_FIREBASE_PROJECT_ID": "nexus-shared",
                        "NEXUS_FIREBASE_WEB_API_KEY": String(repeating: "t", count: 38),
                        "NEXUS_HIGHLIGHT_MEDIA_URL": "https://fixture.onrender.com/clips"]
        return try #require(FirebaseConfiguration.selected(environment: settings, allowsEmulator: false))
    }

    @Test func renderReadinessIsAnonymousAndOnlyRunsAfterInactivity() async throws {
        let id = UUID()
        let clip = clipFixture
        let login = try json(["localId": "player", "idToken": token(reviewer: false)])
        let config = try renderFixture()
        var clock = Date(timeIntervalSince1970: 1_900_000_000)
        var calls: [URLRequest] = []
        let account = FirebaseIdentityService(configuration: config, now: { clock }) { request in
            calls.append(request)
            if request.httpMethod == "POST" { return (login, 200) }
            if request.url?.path == "/healthz" { return (Data("nexus-media-ready-v1".utf8), 200) }
            if request.httpMethod == "PUT" { return (Data(), 204) }
            return (clip, 200)
        }
        await #expect(throws: IdentityIssue.signInAgain) { _ = try await account.highlightMedia(id: id) }
        #expect(calls.isEmpty)
        _ = try await account.signIn(email: "player@example.test", password: "fixture-only")
        #expect(calls.count == 1)
        _ = try await account.highlightMedia(id: id, bytes: clip)
        clock.addTimeInterval(719)
        #expect(try await account.highlightMedia(id: id) == clip)
        clock.addTimeInterval(719)
        _ = try await account.highlightMedia(id: id)
        clock.addTimeInterval(720)
        _ = try await account.highlightMedia(id: id)
        let probes = calls.filter { $0.url?.path == "/healthz" }
        #expect(probes.count == 2)
        for request in probes {
            #expect(request.url?.absoluteString == "https://fixture.onrender.com/healthz")
            #expect(request.httpMethod == "GET" && request.httpBody == nil)
            #expect(request.timeoutInterval == 100)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.value(forHTTPHeaderField: "X-Ios-Bundle-Identifier") == nil)
        }
        let transfers = calls.filter { $0.url?.path.hasPrefix("/clips/") == true }
        #expect(transfers.compactMap(\.httpMethod) == ["PUT", "GET", "GET", "GET"])
        for request in transfers {
            #expect(request.timeoutInterval == 120)
            #expect(request.value(forHTTPHeaderField: "Authorization") != nil)
        }
    }

    @Test func readinessFailureCannotLeakTheTokenOrStartAnUpload() async throws {
        let config = try renderFixture()
        let login = try json(["localId": "player", "idToken": token(reviewer: false)])
        let ready = "nexus-media-ready-v1"
        for (status, body) in [(200,"<html>starting</html>"), (200,ready + "\n"), (503,ready), (302,ready), (0,"")] {
            var media: [URLRequest] = []
            let account = FirebaseIdentityService(configuration: config) { request in
                if request.url?.host == "identitytoolkit.googleapis.com" { return (login, 200) }
                if request.url?.host == "firestore.googleapis.com" { return (Data(), 200) }
                media.append(request)
                if status == 0 { throw URLError(.timedOut) }
                return (Data(body.utf8), status)
            }
            _ = try await account.signIn(email: "player@example.test", password: "fixture-only")
            let service = FirebaseCommunityHighlights(account: account)
            await #expect(throws: FirebaseIdentityService.MediaNotReady.self) {
                try await service.submit(id: UUID(), title: "Late rotation", game: "VALORANT",
                                         allowComments: true, bytes: self.clipFixture)
            }
            #expect(media.count == 1)
            #expect(media.first?.url?.path == "/healthz")
            #expect(media.first?.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(account.identity?.userID == "player")
        }
    }

    @Test func cancellationAndAccountSwitchInvalidatePendingMedia() async throws {
        let config = try renderFixture()
        let clip = clipFixture
        var uid = "first"
        var probes = 0
        var reads = 0
        weak var active: FirebaseIdentityService?
        let account = FirebaseIdentityService(configuration: config) { request in
            if request.httpMethod == "POST" {
                return (try self.json(["localId": uid, "idToken": "fixture"]), 200)
            }
            if request.url?.path == "/healthz" {
                probes += 1
                if probes == 1 { active?.signOut() }
                return (Data("nexus-media-ready-v1".utf8), 200)
            }
            reads += 1
            return (clip, 200)
        }
        active = account
        _ = try await account.signIn(email: "first@example.test", password: "fixture-only")
        let cancelled = Task { @MainActor in try await account.highlightMedia(id: UUID()) }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
        #expect(probes == 0 && reads == 0)
        await #expect(throws: CancellationError.self) { _ = try await account.highlightMedia(id: UUID()) }
        #expect(probes == 1 && reads == 0 && account.identity == nil)
        uid = "second"
        _ = try await account.signIn(email: "second@example.test", password: "fixture-only")
        #expect(try await account.highlightMedia(id: UUID()) == clip)
        #expect(probes == 2 && reads == 1 && account.identity?.userID == "second")
        account.signOut()
        _ = try await account.signIn(email: "second@example.test", password: "fixture-only")
        _ = try await account.highlightMedia(id: UUID())
        #expect(probes == 3)
    }

    @Test func successStatusAloneCannotSubstituteForMediaOrAnUploadReceipt() async throws {
        let clip = clipFixture
        let splash = Data("<html>service starting</html>".utf8)
        var reply = (splash, 200)
        let account = try await signedIn { request in
            #expect(request.url?.port == 8787 && request.timeoutInterval != 120)
            return reply
        }
        let id = UUID()
        await #expect(throws: CaseServiceIssue.invalidResponse) { _ = try await account.highlightMedia(id: id) }
        await #expect(throws: CaseServiceIssue.self) { _ = try await account.highlightMedia(id: id, bytes: clip) }
        reply = (splash, 204)
        await #expect(throws: CaseServiceIssue.self) { _ = try await account.highlightMedia(id: id, bytes: clip) }
        reply = (Data(), 204)
        await #expect(throws: CaseServiceIssue.self) { _ = try await account.highlightMedia(id: id) }
        _ = try await account.highlightMedia(id: id, bytes: clip)
    }

    @Test func renderUploadTimeoutReconcilesTheOriginalBytesWithoutReplayingThePut() async throws {
        let id = UUID()
        let config = try renderFixture()
        let login = try json(["localId": "player", "idToken": token(reviewer: false)])
        let clip = clipFixture
        var methods: [String] = []
        var writes = 0
        let account = FirebaseIdentityService(configuration: config) { request in
            if request.url?.host == "identitytoolkit.googleapis.com" { return (login, 200) }
            if request.url?.host == "firestore.googleapis.com" { writes += 1; return (Data(), 200) }
            if request.url?.path == "/healthz" { return (Data("nexus-media-ready-v1".utf8), 200) }
            #expect(request.url?.lastPathComponent == id.uuidString.lowercased())
            methods.append(request.httpMethod ?? "")
            if request.httpMethod == "PUT" { throw URLError(.timedOut) }
            return (clip, 200)
        }
        _ = try await account.signIn(email: "player@example.test", password: "fixture-only")
        try await FirebaseCommunityHighlights(account: account).submit(id: id, title: "Late rotation",
            game: "VALORANT", allowComments: true, bytes: clip)
        #expect(methods == ["PUT", "GET"])
        #expect(writes == 2)
    }

    @Test func highlightMediaSettingRoutesAuthenticatedUploadAndReadOnlyToConfiguredGateway() async throws {
        let id = UUID()
        let bytes = clipFixture
        let credential = try token(reviewer: false)
        let signIn = try json(["localId": "player", "idToken": credential])
        for base in ["https://media.example.test", "https://media.example.test:8443/api/v1/highlightMedia/",
                     "https://fakeonrender.com", "https://fixture.onrender.com.example.test"] {
            let settings = ["NEXUS_FIREBASE_PROJECT_ID": "nexus-shared", "NEXUS_FIREBASE_WEB_API_KEY": String(repeating: "t", count: 38),
                            "NEXUS_HIGHLIGHT_MEDIA_URL": base]
            let config = try #require(FirebaseConfiguration.selected(environment: settings, allowsEmulator: false))
            var requests: [URLRequest] = []
            let account = FirebaseIdentityService(configuration: config) { request in
                requests.append(request)
                if request.httpMethod == "POST" { return (signIn, 200) }
                return request.httpMethod == "PUT" ? (Data(), 204) : (bytes, 200)
            }
            await #expect(throws: IdentityIssue.signInAgain) { _ = try await account.highlightMedia(id: id, bytes: bytes) }
            #expect(requests.isEmpty)
            _ = try await account.signIn(email: "player@example.test", password: "fixture-only")
            _ = try await account.highlightMedia(id: id, bytes: bytes)
            #expect(try await account.highlightMedia(id: id) == bytes)
            try #require(requests.count == 3)
            #expect(requests[0].url?.host == "identitytoolkit.googleapis.com")
            #expect(requests[1].httpMethod == "PUT" && requests[1].httpBody == bytes)
            #expect(requests[1].value(forHTTPHeaderField: "Content-Type") == "video/mp4")
            #expect(requests[2].httpMethod == "GET")
            let expected = base + (base.hasSuffix("/") ? "" : "/") + id.uuidString.lowercased()
            for request in requests.dropFirst() {
                #expect(request.timeoutInterval == 120)
                #expect(request.url?.absoluteString == expected)
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + credential)
            }
        }
    }

    @Test func createReportBindsOwnerAndTimestampAndPersistsReceipt() async throws {
        let id = UUID()
        var sent: [URLRequest] = []
        let account = try await signedIn { request in
            sent.append(request)
            if request.httpMethod == "POST" { return (try self.json(["commitTime": self.version]), 200) }
            return (try self.json(self.report(id.uuidString, owner: "gamer")), 200)
        }
        let api = FirebaseCaseService(account: account)
        try await api.submitReport(id: id, subject: " val-retake ", reason: "spam", evidence: "Duplicate promotional post")
        let receipt = try await api.record(.reports, id: id.uuidString)
        #expect(receipt.owner == "gamer" && receipt.id == id.uuidString)
        #expect(sent.count == 2 && sent.allSatisfy { $0.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true })
        let writes = try #require(object(sent[0])["writes"] as? [[String: Any]])
        let update = try #require(writes[0]["update"] as? [String: Any])
        let fields = try #require(update["fields"] as? [String: [String: String]])
        #expect(update["name"] as? String == "projects/demo-nexus/databases/(default)/documents/moderationReports/" + id.uuidString)
        #expect(fields["reporterUID"]?["stringValue"] == "gamer" && fields["subjectID"]?["stringValue"] == "val-retake")
        #expect(fields["status"]?["stringValue"] == "pending")
        #expect(writes[0]["currentDocument"] as? [String: Bool] == ["exists": false])
        #expect(writes[0]["updateTransforms"] as? [[String: String]] == [["fieldPath": "createdAt", "setToServerValue":"REQUEST_TIME"]])
    }

    @Test func invalidInputMissingSessionAndOrdinaryReviewerAreRejectedBeforeHTTP() async throws {
        var calls = 0
        let account = try await signedIn { _ in calls += 1; return (Data(),403) }
        let api = FirebaseCaseService(account: account)
        await #expect(throws: CaseServiceIssue.self) { try await api.submitReport(id: UUID(), subject: "  ", reason: "spam", evidence: "case") }
        await #expect(throws: CaseServiceIssue.self) { try await api.apply(displayName: "Name", game: "Game", statement: String(repeating:"a",count:1001)) }
        await #expect(throws: CaseServiceIssue.denied) { try await api.queue(.reports) }
        await #expect(throws: CaseServiceIssue.self) { try await api.record(.reports, id: "../applications") }
        await #expect(throws: IdentityIssue.signInAgain) { try await account.authorized(URLRequest(url: URL(string:"https://example.test/reports")!)) }
        account.signOut()
        await #expect(throws: IdentityIssue.signInAgain) { try await api.apply(displayName: "N", game: "Game", statement: "Experience") }
        #expect(calls == 0)
    }

    @Test func reviewerQueuePaginatesAndDecisionUsesOnlyMutableFieldsAndOptimisticPrecondition() async throws {
        let id = UUID().uuidString
        var sent: [URLRequest] = []
        let account = try await signedIn(reviewer: true) { request in
            sent.append(request)
            if request.httpMethod == "POST" { return (try self.json(["commitTime": self.version]),200) }
            return (try self.json(["documents": [self.report(id)], "nextPageToken":"next+page="]),200)
        }
        let api = FirebaseCaseService(account: account)
        let page = try await api.queue(.reports)
        let record = try #require(page.records.first)
        _ = try await api.queue(.reports, after: page.next)
        try await api.review(record, decision: "actioned", note: " Reviewed evidence ")
        let query = URLComponents(url: try #require(sent[1].url),resolvingAgainstBaseURL:false)?.queryItems
        #expect(query?.first { $0.name == "pageToken" }?.value == "next+page=")
        let w = try #require(object(sent[2])["writes"] as? [[String: Any]])[0]
        #expect(w["currentDocument"] as? [String:String] == ["updateTime":version])
        #expect(w["updateTransforms"] as? [[String: String]] == [["fieldPath":"reviewedAt","setToServerValue":"REQUEST_TIME"]])
        let update = try #require(w["update"] as? [String:Any])
        let fields = try #require(update["fields"] as? [String:[String:String]])
        #expect(Set(fields.keys)==Set(["status","reviewedBy","reviewNote"]))
        #expect(fields["reviewedBy"]?["stringValue"]=="gamer" && fields["reviewNote"]?["stringValue"]=="Reviewed evidence")
    }

    @Test func reviewerCannotReviewOwnRecordOrChangeCompletedDecision() async throws {
        var calls = 0
        let account = try await signedIn(reviewer:true) { _ in calls += 1; return (Data(),403) }
        let api = FirebaseCaseService(account:account)
        let own = ConnectedCase(id:"gamer",collection:.applications,owner:"gamer",subject:"Pilot",detail:"Game",evidence:"Bio",
                                status:"pending",reviewNote:nil,version:version)
        let done = ConnectedCase(id:"other",collection:.applications,owner:"other",subject:"Pilot",detail:"Game",evidence:"Bio",
                                 status:"approved",reviewNote:"Checked",version:version)
        await #expect(throws: CaseServiceIssue.denied) { try await api.review(own,decision:"approved",note:"test") }
        await #expect(throws: CaseServiceIssue.conflict) { try await api.review(done,decision:"rejected",note:"test") }
        #expect(calls==0)
    }

    @Test func ambiguousReportRetrySucceedsOnlyForTheSameOriginalSubmission() async throws {
        let id=UUID()
        let account=try await signedIn { request in
            if request.httpMethod=="POST" { return (try self.json(["error":["status":"ALREADY_EXISTS"]]),409) }
            return (try self.json(self.report(id.uuidString, owner:"gamer")),200)
        }
        let api=FirebaseCaseService(account:account)
        try await api.submitReport(id:id,subject:"val-retake",reason:"spam",evidence:"Duplicate promotional post")
        await #expect(throws: CaseServiceIssue.conflict) { try await api.submitReport(id:id,subject:"other",reason:"spam",evidence:"Changed") }
    }

    @Test func expiredTokenRefreshUsesOfficialContractAndRotatedTokenForFirestore() async throws {
        let clock = Date()
        var now = clock
        var seen: [URLRequest] = []
        let account=FirebaseIdentityService(configuration:.emulator, now:{ now },transport:{ req in
            seen.append(req)
            if req.url?.path.contains("accounts:")==true {
                return (try self.json(["localId":"user","idToken":"before","refreshToken":"a+b&c","expiresIn":"120"]),200)
            }
            if req.url?.path.contains("securetoken.googleapis.com")==true {
                return (try self.json(["user_id":"user","id_token":"after","refresh_token":"rotated","expires_in":"3600"]),200)
            }
            return (Data(),200)
        })
        _ = try await account.signIn(email:"u@example.test",password:"fixture")
        now = clock.addingTimeInterval(110)
        _ = try await account.authorized(URLRequest(url: account.configuration.firestoreURL.appendingPathComponent("coachApplications/user")))
        #expect(seen.count==3 && String(decoding:seen[1].httpBody ?? Data(),as:UTF8.self)=="grant_type=refresh_token&refresh_token=a%2Bb%26c")
        #expect(seen[2].value(forHTTPHeaderField:"Authorization")=="Bearer after")
    }

    @Test func oldFirestoreResponseCannotPopulateAChangedSession() async throws {
        var account: FirebaseIdentityService!
        account=try await signedIn { _ in
            account.signOut()
            return (try self.json(["documents":[]]),200)
        }
        defer { account = nil }
        let api=FirebaseCaseService(account:account)
        await #expect(throws: CancellationError.self) { try await api.record(.applications,id:"gamer") }
        #expect(account.identity == nil)
    }

    @Test func gatewayRejectionDeniesMediaWithoutErasingTheFirebaseSession() async throws {
        var requests = [URLRequest]()
        let account = try await signedIn { request in
            requests.append(request)
            if request.url?.port == 8787 { return (Data(), 401) }
            return (Data(), 200)
        }
        let model = FirebaseWorkspaceModel(account: account)
        await model.perform { nil }?.value
        model.editMessage("Practice later?", viewer: "gamer", peer: "coach")
        let id = UUID()
        await #expect(throws: CaseServiceIssue.denied) { _ = try await account.highlightMedia(id: id) }
        await #expect(throws: CaseServiceIssue.denied) { _ = try await account.highlightMedia(id: id, bytes: Data([1])) }
        #expect(account.identity?.userID == "gamer" && model.identity == account.identity)
        #expect(model.drafts.value(for: "gamer", peer: "coach")?.text == "Practice later?")
        let url = account.configuration.firestoreURL.appendingPathComponent("privatePreferences/gamer")
        let (_, status) = try await account.authorized(URLRequest(url: url))
        #expect(status == 200)
        #expect(requests.compactMap(\.httpMethod) == ["GET", "PUT", "GET"])
    }

    @Test func lateInboxUpdatesCannotReadOrSignOutTheReplacementAccount() async throws {
        var calls = 0
        var identity = "first"
        let account = FirebaseIdentityService { request in
            calls += 1
            guard request.url?.port == 9099 else { throw IdentityIssue.badResponse }
            return (try self.json(["localId": identity, "idToken": "session"]), 200)
        }
        _ = try await account.signIn(email: "first@example.test", password: "fixture-only")
        let stale = FirebaseDirectMessages(account: account, viewer: identity)
        account.signOut()
        identity = "next"
        _ = try await account.signIn(email: "next@example.test", password: "fixture-only")
        await #expect(throws: CancellationError.self) { _ = try await stale.invitations() }
        await #expect(throws: CancellationError.self) { try await stale.invite("other") }
        #expect(calls == 2 && account.identity?.userID == "next")
    }

    @Test func independentReaderLosingAccessClearsTheVisibleWorkspaceImmediately() async throws {
        let account = try await signedIn { _ in (Data(), 401) }
        let model = FirebaseWorkspaceModel(account: account)
        await model.perform { "Signed in" }?.value
        #expect(model.identity?.userID == "gamer")
        await #expect(throws: IdentityIssue.signInAgain) {
            _ = try await FirebaseGamerCards(account: account).read("gamer")
        }
        #expect(model.identity == nil && account.identity == nil)
        #expect(!model.busy && model.failed)
        #expect(model.notice == IdentityIssue.signInAgain.localizedDescription)
        #expect(model.access == .checking)
    }

    @Test func refusalFromFirestoreRemainsAuthoritativeAndDoesNotPopulateQueue() async throws {
        let account=try await signedIn(reviewer:true) { _ in (Data(),403) }
        let model=FirebaseWorkspaceModel(account:account)
        let task=model.perform { _ = try await model.cases.queue(.reports); return "Loaded" }
        await task?.value
        #expect(model.failed && model.notice == CaseServiceIssue.denied.localizedDescription)
        #expect(!model.busy)
        model.endSession()
        #expect(model.notice==nil && model.identity==nil && account.identity==nil)
    }

    @Test func roomMembershipUsesOnlyOwnPathAndLoopbackNamespace() async throws {
        var seen: [URLRequest] = []
        let account = try await signedIn { request in
            seen.append(request)
            if request.httpMethod == "GET" { return (Data(#"{"gamer":true,"other":true}"#.utf8), 200) }
            return (Data(), 200)
        }
        let service = FirebaseLoungeService(account: account)
        try await service.setJoined(true, room: "training_room-1")
        let members = try await service.membership(room: "training_room-1")
        try await service.setJoined(false, room: "training_room-1")
        #expect(members.count == 2 && members.joined)
        #expect(seen.map(\.httpMethod) == ["PUT", "GET", "DELETE"])
        #expect(seen.first?.url?.path == "/loungePresence/training_room-1/gamer.json")
        let url = try #require(seen.first?.url)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(url.host == "127.0.0.1" && url.port == 9000)
        #expect(items?.first { $0.name == "ns" }?.value == "demo-nexus-default-rtdb")
        #expect(items?.first { $0.name == "auth" }?.value?.isEmpty == false)
    }

    @Test func lostSeatAcknowledgementNeedsAConfirmedLeaveAcrossSignIn() async throws {
        let uid = UUID().uuidString
        var status = 503
        var requests = 0
        let first = try await signedIn(uid: uid) { _ in
            requests += 1
            if requests == 1 { throw URLError(.timedOut) }
            return (Data(), status)
        }
        let service = FirebaseLoungeService(account: first)
        await #expect(throws: IdentityIssue.unavailable) { try await service.setJoined(true, room: "alpha") }
        service.observeSeat(false, room: "alpha", owner: uid)
        #expect(service.rememberedRoom() == "alpha")
        await #expect(throws: CaseServiceIssue.self) { try await service.setJoined(true, room: "beta") }
        #expect(requests == 1)
        first.signOut()
        #expect(service.rememberedRoom() == nil)
        let stranger = try await signedIn(uid: UUID().uuidString) { _ in (Data(), 200) }
        #expect(FirebaseLoungeService(account: stranger).rememberedRoom() == nil)
        let restored = try await signedIn(uid: uid) { _ in (Data(), status) }
        let reopened = FirebaseLoungeService(account: restored)
        #expect(reopened.rememberedRoom() == "alpha")
        await #expect(throws: CaseServiceIssue.unavailable) { try await reopened.setJoined(false, room: "alpha") }
        #expect(reopened.rememberedRoom() == "alpha")
        status = 200
        try await reopened.setJoined(false, room: "alpha")
        #expect(reopened.rememberedRoom() == nil)
        try await reopened.setJoined(true, room: "beta")
        #expect(reopened.rememberedRoom() == "beta")
        try await reopened.setJoined(false, room: "beta")
        #expect(reopened.rememberedRoom() == nil)
    }

    @Test func rejectedSeatCannotRemoveAPreviousUnconfirmedJoin() async throws {
        let uid = UUID().uuidString
        var status = 400
        let account = try await signedIn(uid: uid) { _ in (Data(), status) }
        let service = FirebaseLoungeService(account: account)
        await #expect(throws: CaseServiceIssue.self) { try await service.setJoined(true, room: "room") }
        #expect(service.rememberedRoom() == nil)
        status = 503
        await #expect(throws: CaseServiceIssue.unavailable) { try await service.setJoined(true, room: "room") }
        status = 400
        await #expect(throws: CaseServiceIssue.self) { try await service.setJoined(true, room: "room") }
        #expect(service.rememberedRoom() == "room")
        service.observeSeat(true, room: "room", owner: uid)
        service.observeSeat(false, room: "room", owner: uid)
        #expect(service.rememberedRoom() == nil)
    }

    @Test func deniedJoinShowsSuspensionExpiryInWorkspace() async throws {
        let expiry = Date(timeIntervalSince1970: 1_900_000_000)
        let account = try await signedIn { request in
            if request.httpMethod == "PUT" { return (Data(), 401) }
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == "/loungeSuspensions/gamer.json")
            return (Data("1900000000000".utf8), 200)
        }
        let model = FirebaseWorkspaceModel(account: account)
        let task = try #require(model.perform {
            try await FirebaseLoungeService(account: account).setJoined(true, room: "practice")
            return nil
        })
        await task.value
        let end = DateFormatter.localizedString(from: expiry, dateStyle: .medium, timeStyle: .medium)
        #expect(model.failed)
        #expect(model.notice == "You’re suspended from lounges. You can join again after \(end).")
    }

    @Test func otherJoinDenialsAndLeaveDenialsKeepTheirOrdinaryMessage() async throws {
        var methods: [String] = []
        let account = try await signedIn { request in
            methods.append(request.httpMethod ?? "")
            return (Data(), 403)
        }
        let service = FirebaseLoungeService(account: account)
        for join in [true, false] {
            await #expect(throws: CaseServiceIssue.denied) { try await service.setJoined(join, room: "practice") }
        }
        #expect(methods == ["PUT", "GET", "DELETE"])
    }

    @Test func malformedRoomOrForbiddenRecordCannotCorruptSession() async throws {
        var calls = 0
        let account = try await signedIn { _ in calls += 1; return (Data(), 401) }
        let service = FirebaseLoungeService(account: account)
        for room in ["x/y", "", ".json", "a\n"] {
            await #expect(throws: CaseServiceIssue.self) { try await service.membership(room: room) }
        }
        #expect(calls == 0)
        await #expect(throws: CaseServiceIssue.denied) { try await service.membership(room: "test") }
        #expect(calls == 1 && account.identity?.userID == "gamer")
    }

    @Test func regionalRealtimeConfigurationAcceptsOnlyTheConfiguredProject() throws {
        var env = ["NEXUS_FIREBASE_PROJECT_ID": "team-nexus", "NEXUS_FIREBASE_WEB_API_KEY": String(repeating: "T", count: 32)]
        for key in ["NEXUS_FIREBASE_PROJECT_ID", "NEXUS_FIREBASE_WEB_API_KEY"] {
            var malformed = env
            malformed[key, default: ""] += "\n"
            #expect(FirebaseConfiguration.selected(environment: malformed, allowsEmulator: true) == nil)
        }
        env["NEXUS_FIREBASE_DATABASE_URL"] = "https://team-nexus-default-rtdb.europe-west1.firebasedatabase.app"
        #expect(FirebaseConfiguration.selected(environment: env, allowsEmulator: false)?.databaseOrigin.host == "team-nexus-default-rtdb.europe-west1.firebasedatabase.app")
        for url in ["https://team-nexus-default-rtdb.firebaseio.com\n", "https://example.test", "https://other-default-rtdb.firebaseio.com", "http://team-nexus-default-rtdb.firebaseio.com",
                    "https://team-nexus-default-rtdb.firebaseio.com/path", "https://team-nexus-default-rtdb.firebaseio.com?arg=x"] {
            env["NEXUS_FIREBASE_DATABASE_URL"] = url
            #expect(FirebaseConfiguration.selected(environment: env, allowsEmulator: false) == nil)
        }
    }

    @Test func trustedCoachClaimNeverUnlocksModerationAndMissingClaimStaysPlayer() async throws {
        for coach in [true, false] {
            let bytes = try json(["coach": coach])
            let claimToken = "header." + bytes.base64EncodedString().replacingOccurrences(of: "=", with: "") + ".fixture"
            let data = try json(["localId": "approved-user", "idToken": claimToken])
            let service = FirebaseIdentityService { _ in (data, 200) }
            let identity = try await service.signIn(email: "coach@example.test", password: "fixture")
            #expect(identity.isCoach == coach && !identity.isReviewer)
            await #expect(throws: CaseServiceIssue.denied) { try await FirebaseCaseService(account: service).queue(.reports) }
        }
        let plain = try await signedIn { _ in (Data(), 403) }
        #expect(plain.identity?.isCoach == false && plain.identity?.isReviewer == false)
    }

    @Test func privateSquadUsesCurrentMemberReadAndUnsharesExpiredAccess() async throws {
        let login = try json(["localId": "player", "idToken": token(reviewer: false)])
        var clock = Date(timeIntervalSince1970: 1_900_000_000)
        let config = try #require(FirebaseConfiguration.selected(environment: [
            "NEXUS_FIREBASE_PROJECT_ID":"fixture-example",
            "NEXUS_FIREBASE_WEB_API_KEY":String(repeating: "z", count: 39),
            "NEXUS_HIGHLIGHT_MEDIA_URL":"https://example.test"], allowsEmulator: false))
        var requested = 0
        var confirmed = 0
        var allowed = false
        let account = FirebaseIdentityService(configuration: config, now: { clock }) { request in
            if request.url?.host == "identitytoolkit.googleapis.com" { return (login, 200) }
            if request.url?.host == "example.test" {
                #expect(request.url?.path == "/v1/squad-grants")
                if request.httpMethod == "GET" {
                    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                    return (Data("nexus-squad-grants-v1".utf8), 200)
                }
                #expect(request.value(forHTTPHeaderField: "Authorization") != nil)
                #expect(request.httpMethod == "POST")
                requested += 1
                if requested == 4 { return (Data(), 409) }
                return (try self.json(["ok":true,"expiresAt":Int64(clock.timeIntervalSince1970*1000)+15000]),200)
            }
            #expect(request.url?.path == "/squadLounges/voice-rl-doubles/members/player.json")
            confirmed += 1
            return allowed ? (Data("true".utf8),200) : (Data(),403)
        }
        _ = try await account.signIn(email: "player@example.test", password: "fixture-only")
        await #expect(throws: CaseServiceIssue.denied) { _ = try await account.maintainLease("rl-doubles", joining: true) }
        allowed = true
        #expect(try await account.maintainLease("rl-doubles", joining: true))
        #expect(try await account.maintainLease("rl-doubles"))
        #expect(requested == 2 && confirmed == 2)
        clock.addTimeInterval(8)
        #expect(try await account.maintainLease("rl-doubles"))
        #expect(requested == 3 && confirmed == 3)
        clock.addTimeInterval(16)
        await #expect(throws: CaseServiceIssue.denied) { _ = try await account.maintainLease("rl-doubles") }
        #expect(requested == 3)
        #expect(try await account.maintainLease("rl-doubles", joining: true))
        #expect(requested == 5 && confirmed == 4)
        account.endLease("rl-doubles")
        #expect(try await account.maintainLease("rl-doubles") == false)
        #expect(try await account.maintainLease("rl-doubles", joining: true))
        account.signOut()
        await #expect(throws: IdentityIssue.signInAgain) { _ = try await account.maintainLease("rl-doubles") }
        _ = try await account.signIn(email: "player@example.test", password: "fixture-only")
        #expect(try await account.maintainLease("rl-doubles") == false)
    }

    @Test func privateLoungeDoesNotConfuseSeatsWithGrantsAndRecoversWithoutRejoining() async throws {
        let login = try json(["localId": "player", "idToken": token(reviewer: false)])
        let config = try #require(FirebaseConfiguration.selected(environment: [
            "NEXUS_FIREBASE_PROJECT_ID":"fixture-example",
            "NEXUS_FIREBASE_WEB_API_KEY":String(repeating: "z", count: 39),
            "NEXUS_HIGHLIGHT_MEDIA_URL":"https://example.test"], allowsEmulator: false))
        let seats = Data(#"{"fields":{"members":{"arrayValue":{"values":[{"stringValue":"player"},{"stringValue":"peer"}]}}},"updateTime":"v1"}"#.utf8)
        let clock = Date(timeIntervalSince1970: 1_900_000_000)
        var probes = 0
        var requests = 0
        var reads = 0
        var authorized = false
        var awakeAt = 100
        var denied = false
        let client = FirebaseIdentityService(configuration: config, now: { clock }) { request in
            guard let url = request.url else { throw IdentityIssue.badResponse }
            if url.host == "identitytoolkit.googleapis.com" { return (login, 200) }
            if url.host == "firestore.googleapis.com" {
                #expect(url.path.hasSuffix("/squadRosters/rl-doubles"))
                #expect(request.httpMethod == "GET")
                return (seats, 200)
            }
            if url.host == "example.test" {
                #expect(url.path == "/v1/squad-grants")
                if request.httpMethod == "GET" {
                    #expect(request.httpBody == nil && request.value(forHTTPHeaderField: "Authorization") == nil)
                    probes += 1
                    if probes < awakeAt { return (Data(),503) }
                    return (Data("nexus-squad-grants-v1".utf8),200)
                }
                #expect(request.value(forHTTPHeaderField: "Authorization") != nil)
                #expect(request.httpMethod == "POST" && probes >= awakeAt)
                requests += 1
                if denied { return (Data(),403) }
                authorized = true
                return (try self.json(["ok":true,"expiresAt":Int64(clock.timeIntervalSince1970 * 1000) + 15000]),200)
            }
            #expect(url.path == "/squadLounges/voice-rl-doubles/members/player.json")
            #expect(request.httpMethod == "GET")
            reads += 1
            return authorized ? (Data("true".utf8),200) : (Data(),403)
        }
        _ = try await client.signIn(email: "player@example.test", password: "fixture-only")
        let service = FirebaseSquadMembership(account: client)
        await #expect(throws: FirebaseSquadMembership.LoungeAccessIssue.serviceUnavailable) {
            try await service.waitForLoungeAccess("rl-doubles")
        }
        #expect(probes == 2 && requests == 0 && reads == 4)
        #expect(try await service.roster("rl-doubles").joined)
        // A separately authorized roster watcher can still issue a real grant.
        authorized = true
        try await service.waitForLoungeAccess("rl-doubles")
        #expect(requests == 0 && reads == 5)
        // A fresh denial from the grant service wins over any older grant.
        awakeAt = probes + 1
        denied = true
        await #expect(throws: CaseServiceIssue.denied) {
            try await service.waitForLoungeAccess("rl-doubles")
        }
        #expect(requests == 1 && reads == 5)
        denied = false
        authorized = false
        awakeAt = probes + 2
        try await service.waitForLoungeAccess("rl-doubles")
        #expect(requests == 2 && probes == awakeAt && reads == 6)
    }

    @Test func mediaOnlyHostNeverReceivesSquadBearerOrRoomIdentity() async throws {
        let login = try json(["localId": "player", "idToken": token(reviewer: false)])
        let config = try #require(FirebaseConfiguration.selected(environment: [
            "NEXUS_FIREBASE_PROJECT_ID":"fixture-example",
            "NEXUS_FIREBASE_WEB_API_KEY":String(repeating: "z", count: 39),
            "NEXUS_HIGHLIGHT_MEDIA_URL":"https://example.test"], allowsEmulator: false))
        var probes = 0
        let account = FirebaseIdentityService(configuration: config) { request in
            if request.url?.host == "identitytoolkit.googleapis.com" { return (login, 200) }
            probes += 1
            #expect(request.httpBody == nil && request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            return (Data("nexus-media-ready-v1".utf8),200)
        }
        _ = try await account.signIn(email: "player@example.test", password: "fixture-only")
        #expect(try await account.maintainLease("rl-doubles", joining: true) == false)
        #expect(probes == 1)
    }

    @Test func gatewayChecksCapabilitiesBeforeSendingReviewerOrBookingContext() async throws {
        let config = try #require(FirebaseConfiguration.selected(environment: [
            "NEXUS_FIREBASE_PROJECT_ID":"fixture-example",
            "NEXUS_FIREBASE_WEB_API_KEY":String(repeating: "z", count: 39),
            "NEXUS_HIGHLIGHT_MEDIA_URL":"https://example.test"], allowsEmulator: false))
        let id = UUID().uuidString
        let login = try json(["localId": "reviewer", "idToken": token(reviewer: true)])
        var available = false
        var posted = 0
        var event = ""
        let account = FirebaseIdentityService(configuration: config) { request in
            if request.url?.host == "identitytoolkit.googleapis.com" { return (login, 200) }
            #expect(request.url?.absoluteString == "https://example.test/v1/resolve")
            if request.httpMethod == "GET" {
                #expect(request.httpBody == nil && request.value(forHTTPHeaderField: "Authorization") == nil)
                return (Data((available ? "nexus-actions-v1" : "nexus-media-ready-v1").utf8), 200)
            }
            let bytes = try #require(request.httpBody)
            let payload = try JSONDecoder().decode([String:String].self, from: bytes)
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)
            #expect(payload == ["event":event, "reference":id])
            posted += 1
            if posted == 1 { return (Data("not confirmed".utf8), 200) }
            if posted == 2 { return (Data(), 403) }
            return (Data("nexus-confirmed-v1".utf8), 200)
        }
        _ = try await account.signIn(email: "staff@example.test", password: "fixture-only")
        #expect(try await !account.synchronize(.report, reference: id))
        #expect(posted == 0)
        available = true
        event = "report"
        #expect(try await !account.synchronize(.report, reference: id))
        await #expect(throws: CaseServiceIssue.denied) { _ = try await account.synchronize(.report, reference: id) }
        #expect(account.identity?.isReviewer == true)
        event = "booking"
        #expect(try await account.synchronize(.booking, reference: id))
        event = "coach"
        #expect(try await account.synchronize(.coach, reference: id))
        await #expect(throws: CaseServiceIssue.denied) { _ = try await account.synchronize(.coach, reference: "reviewer") }
        await #expect(throws: CaseServiceIssue.denied) { _ = try await account.synchronize(.coach, reference: "../app") }
        #expect(posted == 4)
    }

    @Test func ordinaryPlayerCannotRequestApprovalOrSanctionEvenWithValidReference() async throws {
        let account = try await signedIn { _ in Issue.record("unexpected request"); return (Data(), 500) }
        let id = UUID().uuidString
        await #expect(throws: CaseServiceIssue.denied) { _ = try await account.synchronize(.report, reference:id) }
        await #expect(throws: CaseServiceIssue.denied) { _ = try await account.synchronize(.coach, reference:"peer") }
        #expect(try await !account.synchronize(.booking, reference:id))
    }
}
