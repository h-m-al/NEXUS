import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import NexusDiscoveryCore

@Suite @MainActor
struct FirebaseCredentialResponseTests {
    private let login = Data(#"{"localId":"reviewer","idToken":"old","refreshToken":"refresh-fixture","expiresIn":"3600"}"#.utf8)

    private func mutation(_ service: FirebaseIdentityService) -> URLRequest {
        var request = URLRequest(url: URL(string: service.configuration.firestoreURL.absoluteString + ":commit")!)
        request.httpMethod = "POST"
        return request
    }

    @Test func earlierWrite401AfterStreamRenewalKeepsTheRotatedSessionAndIsNotRetried() async throws {
        let reached = AsyncStream<Void>.makeStream(), release = AsyncStream<Void>.makeStream()
        defer { reached.continuation.finish(); release.continuation.finish() }
        var writeCalls = 0
        var readCredential: String?
        let rejection = Data("rejected".utf8)
        let service = FirebaseIdentityService { request in
            if request.url?.path.contains("accounts:") == true { return (self.login, 200) }
            if request.url?.path.contains("securetoken.googleapis.com") == true {
                return (Data(#"{"user_id":"reviewer","id_token":"new","refresh_token":"next","expires_in":"3600"}"#.utf8), 200)
            }
            if request.httpMethod == "POST" {
                writeCalls += 1
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer old")
                reached.continuation.yield(())
                var gate = release.stream.makeAsyncIterator()
                _ = await gate.next()
                return (rejection, 401)
            }
            readCredential = request.value(forHTTPHeaderField: "Authorization")
            return (Data(), 200)
        }
        _ = try await service.signIn(email: "reviewer@example.test", password: "fixture-only")
        var sessionEnded = false
        let handler = service.onSessionEnd { sessionEnded = true }
        defer { service.removeSessionEndHandler(handler) }
        let write = Task { @MainActor in try await service.authorized(self.mutation(service)) }
        var started = reached.stream.makeAsyncIterator()
        _ = await started.next()
        do {
            let stream = URLRequest(url: service.configuration.databaseOrigin.appendingPathComponent("loungePresence/test.json"))
            _ = try await service.preparePresenceStream(stream, refreshToken: true)
        } catch {
            release.continuation.yield(())
            throw error
        }
        release.continuation.yield(())
        let (body, status) = try await write.value
        #expect(status == 401 && body == rejection && writeCalls == 1)
        #expect(service.identity?.userID == "reviewer" && !sessionEnded)
        let read = URLRequest(url: service.configuration.firestoreURL.appendingPathComponent("coachApplications/reviewer"))
        _ = try await service.authorized(read)
        #expect(readCredential == "Bearer new")
    }

    @Test func currentCredential401EndsTheSessionAndDoesNotReplayTheWrite() async throws {
        var writeCalls = 0
        let service = FirebaseIdentityService { request in
            if request.url?.path.contains("accounts:") == true { return (self.login, 200) }
            writeCalls += 1
            return (Data(), 401)
        }
        _ = try await service.signIn(email: "reviewer@example.test", password: "fixture-only")
        var ended = 0
        _ = service.onSessionEnd { ended += 1 }
        await #expect(throws: IdentityIssue.signInAgain) { try await service.authorized(self.mutation(service)) }
        #expect(writeCalls == 1 && ended == 1 && service.identity == nil)
    }
}
