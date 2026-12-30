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

    @Test func highlightMediaSettingRoutesAuthenticatedUploadAndReadOnlyToConfiguredGateway() async throws {
        let id = UUID()
        let bytes = Data("clip fixture".utf8)
        let credential = try token(reviewer: false)
        let signIn = try json(["localId": "player", "idToken": credential])
        for base in ["https://media.example.test", "https://media.example.test:8443/api/v1/highlightMedia/"] {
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
}
