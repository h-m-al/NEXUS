import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import EmulatorTestSupport
@testable import NexusDiscoveryCore

@Suite @MainActor struct ConnectedWarningTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func uncertainWarningAfterCommitRequiresAFreshReadAndNeverDuplicatesPrivateDelivery() async throws {
        let (author, _, _) = try await ModerationLoopback.registration()
        let (player, _, _) = try await ModerationLoopback.registration()
        let (authority, login, password) = try await ModerationLoopback.registration(moderator: true)
        let staff = try #require(authority.identity?.userID)
        authority.signOut()
        let id = UUID()
        let playerID = try #require(player.identity?.userID)
        let original = FirebaseCaseService(account: author)
        try await original.submitReport(id: id, subject: "lounge-ranked", reason: "Room conduct",
                                        evidence: "Repeated interruptions", reportedUID: playerID)
        var writes = 0
        var missedRead = false
        let session = FirebaseIdentityService(configuration: .emulator) { request in
            let path = request.url?.path ?? ""
            let response = try await ModerationLoopback.isolatedRequest(request)
            if path.hasSuffix(":commit") {
                writes += 1
                if writes == 1 {
                    try #require(response.1 == 200)
                    throw URLError(.networkConnectionLost)
                }
            }
            if writes == 1, !missedRead, path.hasSuffix("/" + id.uuidString) {
                missedRead = true
                throw URLError(.notConnectedToInternet)
            }
            return response
        }
        let identity = try await session.signIn(email: login, password: password)
        try #require(identity.userID == staff && identity.isReviewer)
        let desk = FirebaseCaseService(account: session)
        let before = try await desk.record(.reports, id: id.uuidString)
        let warning = "Allow other people to finish speaking."
        let context = "A second player confirmed this issue."
        await #expect(throws: IdentityIssue.unavailable) {
            _ = try await desk.review(before, decision: "warned", note: warning, staffContext: context)
        }
        try #require(writes == 1)
        await #expect(throws: IdentityIssue.unavailable) {
            _ = try await desk.record(.reports, id: id.uuidString)
        }
        try #require(missedRead)
        let latest = try await desk.record(.reports, id: id.uuidString)
        #expect(try latest.readback(after: before, reviewer: staff, requested: "warned") == .recorded)
        #expect(try latest.readback(after: before, reviewer: staff, requested: "dismissed") == .otherDecision)
        #expect(try await desk.staffContext(for: latest) == context)
        let receipt = try await original.record(.reports, id: id.uuidString)
        #expect(receipt == latest)
        #expect(receipt.reviewNote == "Warning issued to the reported player.")
        await #expect(throws: CaseServiceIssue.denied) { _ = try await original.staffContext(for: latest) }
        let notices = try await FirebasePlayerWarnings(account: player).page().notices
        #expect(notices.count == 1)
        #expect(notices.first?.message == warning)
        #expect(notices.first?.id == id.uuidString)
        #expect(writes == 1)
    }

    @Test func moderationFixturesIsolatePrincipalsAndRejectNonLoopbackDestinations() throws {
        let first = ModerationLoopback.configuration(), second = ModerationLoopback.configuration()
        #expect(first !== second)
        for config in [first, second] {
            #expect(config.urlCache == nil)
            #expect(config.urlCredentialStorage == nil)
            #expect(config.httpCookieStorage == nil)
            #expect(!config.httpShouldSetCookies)
            #expect(config.requestCachePolicy == .reloadIgnoringLocalCacheData)
            #expect(config.timeoutIntervalForRequest == 12)
        }
        for value in ["https://example.test", "http://127.0.0.1:8787", "https://127.0.0.1:9099/",
                      "http://127.0.0.1:8080/a#b", "http://ignored@127.0.0.1:9099", "http://127.0.0.1.example.test:8080"] {
            let url = try #require(URL(string: value))
            #expect(throws: IdentityIssue.unavailable) { _ = try ModerationLoopback.url(url) }
        }
        let local = try #require(URL(string: "http://127.0.0.1:8080/sample"))
        let target = try ModerationLoopback.url(local)
        #expect(target.host == "127.0.0.1" && target.path == "/sample")
        #expect([8080,8188].contains(target.port ?? 0))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func privateAppealRequiresAnIndependentReviewerAndAtomicReasonedResult() async throws {
        let (player, email, password) = try await ModerationLoopback.registration()
        let (author, _, _) = try await ModerationLoopback.registration()
        let (outsider, _, _) = try await ModerationLoopback.registration()
        let (issuer, _, _) = try await ModerationLoopback.registration(moderator: true)
        let (independent, _, _) = try await ModerationLoopback.registration(moderator: true)
        let (otherStaff, _, _) = try await ModerationLoopback.registration(moderator: true)
        let uid = try #require(player.identity?.userID)
        let original = FirebaseCaseService(account: issuer)
        let notices = FirebasePlayerWarnings(account: player)
        let mine = FirebaseWarningAppeals(account: player)
        let desk = FirebaseWarningAppeals(account: independent)
        let actor = FirebaseCaseService(account: author)
        for choice in [WarningAppeal.Status.withdrawn, .upheld] {
            let id = UUID()
            try await actor.submitReport(id: id, subject: "fixture-room", reason: "Chat conduct",
                                         evidence: "Private report evidence", reportedUID: uid)
            let pending = try await original.record(.reports, id: id.uuidString)
            _ = try await original.review(pending, decision: "warned", note: "Please take turns in the room.")
            let issued = try await original.record(.reports, id: id.uuidString)
            let notice = try #require(try await notices.page().notices.first { $0.id == id.uuidString })
            #expect(notice.appealable && notice.acknowledgedAt == nil)
            let statement = "I was responding to a question. Please check the earlier exchange."
            await #expect(throws: CaseServiceIssue.denied) { _ = try await mine.submit(notice, statement: statement) }
            try await notices.acknowledge(notice)
            let seen = try #require(try await notices.page().notices.first { $0.id == id.uuidString })
            #expect(try await mine.lookup(id: seen.id) == nil)
            await #expect(throws: CaseServiceIssue.self) { _ = try await mine.submit(seen, statement: "  ") }
            let lodged = try await mine.submit(seen, statement: statement)
            #expect(lodged.status == .pending && lodged.reply == nil)
            #expect(try await mine.submit(seen, statement: statement) == lodged)
            await #expect(throws: CaseServiceIssue.self) { _ = try await mine.submit(seen, statement: "Different explanation") }
            #expect(try await notices.page().notices.first { $0.id == seen.id }?.appealedAt == lodged.submitted)
            await #expect(throws: CaseServiceIssue.denied) { _ = try await mine.page() }
            let path = player.configuration.firestoreURL.appendingPathComponent("warningAppeals/" + seen.id)
            for third in [author, outsider] {
                #expect(try await third.authorized(URLRequest(url: path)).1 == 403)
            }
            #expect(try await desk.page().appeals.contains(lodged))
            let reply = choice == .upheld ? "The reported interruption is supported by context."
                                           : "The earlier exchange changes the finding."
            await #expect(throws: CaseServiceIssue.self) {
                _ = try await desk.decide(lodged, original: issued, outcome: choice, explanation: "   ")
            }
            // Even a forged local reviewer identity cannot trick the rules.
            var altered = issued
            altered.reviewerUID = "not-the-issuer"
            let issuerDesk = FirebaseWarningAppeals(account: issuer)
            await #expect(throws: CaseServiceIssue.denied) {
                _ = try await issuerDesk.decide(lodged, original: altered, outcome: choice, explanation: reply)
            }
            #expect(try await mine.lookup(id: seen.id) == lodged)
            let result = try await desk.decide(lodged, original: issued, outcome: choice, explanation: reply)
            #expect(result.status == choice && result.reply == reply && result.decided != nil)
            #expect(try await desk.decide(lodged, original: issued, outcome: choice, explanation: reply) == result)
            await #expect(throws: CaseServiceIssue.self) {
                _ = try await FirebaseWarningAppeals(account: otherStaff).decide(lodged, original: issued,
                                                                                outcome: choice, explanation: reply)
            }
            let audit = path.appendingPathComponent("audit/decision")
            for third in [author, player, outsider] {
                #expect(try await third.authorized(URLRequest(url: audit)).1 == 403)
            }
            #expect(try await independent.authorized(URLRequest(url: audit)).1 == 200)
            player.signOut()
            _ = try await player.signIn(email: email, password: password)
            #expect(try await mine.lookup(id: seen.id) == result)
            let updated = try #require(try await notices.page().notices.first { $0.id == seen.id })
            #expect(updated.withdrawnAt == (choice == .withdrawn ? result.decided : nil))
            #expect(updated.acknowledgedAt == seen.acknowledgedAt)
            #expect(try await actor.record(.reports, id: id.uuidString) == issued)
            let (raw, status) = try await player.authorized(URLRequest(url: path))
            #expect(status == 200)
            let text = String(decoding: raw, as: UTF8.self)
            #expect(!text.contains("Private report evidence"))
            let staffID = try #require(independent.identity?.userID)
            #expect(!text.contains(staffID))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func confirmedWarningIsDeliveredPrivatelyAndAcknowledgedOnceAfterSignIn() async throws {
        let (reporter, _, _) = try await ModerationLoopback.registration()
        let (target, email, password) = try await ModerationLoopback.registration()
        let (moderator, _, _) = try await ModerationLoopback.registration(moderator: true)
        let (other, _, _) = try await ModerationLoopback.registration()
        let targetID = try #require(target.identity?.userID)
        let id = UUID()
        let cases = FirebaseCaseService(account: reporter), review = FirebaseCaseService(account: moderator)
        try await cases.submitReport(id: id, subject: "room-fixture", reason: "Disruption", evidence: "Repeated insults", reportedUID: targetID)
        let item = try await review.record(.reports, id: id.uuidString)
        await #expect(throws: CaseServiceIssue.denied) { try await cases.review(item, decision: "warned", note: "Unapproved") }
        let message = "Please keep voice chat respectful."
        let internalDetail = "Cross-check the second incident with staff."
        #expect(try await review.staffContext(for: item) == nil)
        #expect(try await review.review(item, decision: "warned", note: message, staffContext: internalDetail) == "warned")
        let receipt = try await cases.record(.reports, id: id.uuidString)
        #expect(receipt.status == "warned" && receipt.reviewNote != message)
        let staffPath = target.configuration.firestoreURL.appendingPathComponent("moderationReports/" + item.id + "/reviewContext/staff")
        let parent = reporter.configuration.firestoreURL.appendingPathComponent("moderationReports").appendingPathComponent(item.id)
        for viewer in [target, reporter, other] {
            #expect(try await viewer.authorized(URLRequest(url: staffPath)).1 == 403)
        }
        let (visible, result) = try await reporter.authorized(URLRequest(url: parent))
        #expect(result == 200)
        #expect(!String(decoding: visible, as: UTF8.self).contains(internalDetail))
        #expect(try await review.staffContext(for: receipt) == internalDetail)
        let (second, _, _) = try await ModerationLoopback.registration(moderator: true)
        #expect(try await FirebaseCaseService(account: second).staffContext(for: receipt) == internalDetail)
        var deletion = URLRequest(url: staffPath)
        deletion.httpMethod = "DELETE"
        #expect(try await moderator.authorized(deletion).1 == 403)
        #expect(try await review.staffContext(for: receipt) == internalDetail)
        let path = target.configuration.firestoreURL.appendingPathComponent("accountWarnings").appendingPathComponent(targetID)
            .appendingPathComponent("notices").appendingPathComponent(id.uuidString)
        for outsider in [reporter, other, moderator] {
            #expect(try await outsider.authorized(URLRequest(url: path)).1 == 403)
        }
        target.signOut()
        let reopened = ModerationLoopback.client()
        _ = try await reopened.signIn(email: email, password: password)
        let warnings = FirebasePlayerWarnings(account: reopened)
        #expect(try await warnings.hasUnread())
        let notice = try #require(try await warnings.page().notices.first)
        #expect(notice.id == id.uuidString && notice.message == message && notice.acknowledgedAt == nil)
        try await warnings.acknowledge(notice)
        try await warnings.acknowledge(notice)
        #expect(try await !warnings.hasUnread())
        reopened.signOut()
        _ = try await reopened.signIn(email: email, password: password)
        #expect(try await warnings.page().notices.first?.acknowledgedAt != nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_TEST_EMULATORS"] == "1"), LocalFirebase())
    func loungeRestrictionExplainsTheCategoryWithoutExposingTheReport() async throws {
        let (reporter, _, _) = try await ModerationLoopback.registration()
        let (target, _, _) = try await ModerationLoopback.registration()
        let (moderator, _, _) = try await ModerationLoopback.registration(moderator: true)
        let uid = try #require(target.identity?.userID)
        let reports = FirebaseCaseService(account: reporter), review = FirebaseCaseService(account: moderator)
        let id = UUID(), room = "member-" + UUID().uuidString
        try await FirebaseLoungeService(account: target).setJoined(true, room: room)
        try await reports.submitReport(id: id, subject: "lounge-" + room, reason: "Disruption",
            evidence: "Unwanted interference during a call", reportedUID: uid)
        let item = try await review.record(.reports, id: id.uuidString)
        #expect(try await review.review(item, decision: "suspended", note: "Reviewed specific details.", playerReason: .disruption) == "suspended")
        let receipt = try await reports.record(.reports, id: id.uuidString)
        #expect(receipt.playerReason == .disruption && receipt.status == "suspended")
        let warnings = FirebasePlayerWarnings(account: target)
        let notice = try #require(try await warnings.page().notices.first)
        #expect(notice.message == "Lounge suspension (7 days) · Disruptive conduct")
        #expect(!notice.appealable)
        await #expect(throws: CaseServiceIssue.denied) {
            _ = try await FirebaseWarningAppeals(account: target).lookup(id: notice.id)
        }
        #expect(try await warnings.hasUnread())
        await #expect(throws: CaseServiceIssue.denied) { try await FirebaseCaseService(account: target).record(.reports, id: id.uuidString) }
        let path = target.configuration.firestoreURL.appendingPathComponent("accountWarnings/" + uid + "/notices/" + id.uuidString)
        for outsider in [reporter, moderator] {
            #expect(try await outsider.authorized(URLRequest(url: path)).1 == 403)
        }
        await #expect(throws: LoungeSuspension.self) {
            try await FirebaseLoungeService(account: target).setJoined(true, room: "different-" + UUID().uuidString)
        }
        try await FirebaseLoungeService(account: reporter).setJoined(true, room: room)
        #expect(try await FirebaseLoungeService(account: reporter).membership(room: room).joined)
        await #expect(throws: CaseServiceIssue.self) {
            try await review.review(item, decision: "suspended", note: "Stale decision", playerReason: .spam)
        }
        #expect(try await warnings.page().notices.count == 1)
    }
}
