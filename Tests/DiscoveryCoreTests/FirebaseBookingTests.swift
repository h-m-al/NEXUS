import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import NexusDiscoveryCore

@Suite @MainActor
struct FirebaseBookingTests {
    @Test func calendarGroupsMarkerReadsAndFailsClosedOnIncompleteOrAmbiguousResults() async throws {
        let first = (Int(Date().timeIntervalSince1970 / 900) + 150) * 900
        let starts = [0,1,8,12,16].map { first + 900 * $0 }
        let base = FirebaseConfiguration.emulator.databaseName + "/documents/coachDirectory/"
        var batches: [[String]] = []
        var malformed = ""
        let actor = FirebaseIdentityService(configuration: .emulator) { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("accounts:signInWithPassword") {
                return (Data(#"{"localId":"viewer","idToken":"test"}"#.utf8), 200)
            }
            if path.hasSuffix("/coachDirectory/coach:runQuery") {
                var docs: [[String: Any]] = []
                for epoch in starts.reversed() {
                    let fields = ["startEpoch": ["integerValue": String(epoch)], "minutes": ["integerValue":"60"]]
                    let doc: [String: Any] = ["name": base + "coach/openings/" + String(epoch),
                                              "updateTime": "v1", "fields": fields]
                    docs.append(["document":doc])
                }
                return (try JSONSerialization.data(withJSONObject: docs), 200)
            }
            guard path.hasSuffix(":batchGet"), let body = request.httpBody,
                  let names = try JSONDecoder().decode([String:[String]].self, from: body)["documents"] else {
                Issue.record("Unexpected calendar request")
                return (Data(), 400)
            }
            batches.append(names)
            let taken = Set([base + "viewer/occupied/" + String(starts[1]), base + "coach/occupied/" + String(starts[3])])
            var rows: [[String: Any]] = []
            for key in names.reversed() {
                if taken.contains(key) { rows.append(["found":["name":key]]) }
                else { rows.append(["missing":key]) }
            }
            switch malformed {
            case "omitted": rows.removeLast()
            case "duplicate": rows.append(rows[0])
            case "contradictory": rows[0] = ["found":["name":names.last!], "missing": names.last!]
            case "another account": rows[0] = ["missing": base + "other/occupied/" + String(first)]
            default: break
            }
            return (try JSONSerialization.data(withJSONObject: rows), 200)
        }
        _ = try await actor.signIn(email: "viewer@example.test", password: "testing123")
        let service = FirebaseBookingService(account: actor)
        let slots = try await service.openings(coach: "coach")
        #expect(slots.map(\.id) == [String(starts[2]), String(starts[4])])
        #expect(batches.map(\.count) == [10,16,8])
        #expect(batches.allSatisfy { Set($0).count == $0.count })
        batches.removeAll()
        #expect(try await service.nextOpening(coach: "coach")?.id == String(starts[2]))
        #expect(batches.count == 3)
        for shape in ["omitted","duplicate","contradictory","another account"] {
            malformed = shape
            await #expect(throws: BookingServiceIssue.invalidResponse) {
                _ = try await service.openings(coach: "coach")
            }
        }
    }

    @Test func returningFromMessagesRechecksTheQuoteBeforeReusingAnySelection() throws {
        typealias Booking = FirebaseBookingService
        let now = Date(timeIntervalSince1970: 1_900_000_800)
        let slot = Booking.Opening(id: "1900001700", start: now.addingTimeInterval(900), minutes: 45, version: "1")
        let coach = Booking.Coach(id: "coach", name: "Test", game: "Rocket League", hourlyFils: 3600, version: "a")
        var draft = Booking.Draft()
        #expect(!draft.needsDiscard)
        draft.focus = "Recovery after a save"
        draft.opening = slot
        let key = draft.requestID
        let same = draft.revalidate(coach, latest: coach, from: [slot], now: now)
        #expect(same == .unchanged && draft.needsDiscard && draft.requestID == key)
        var repriced = coach
        repriced.version = "b"
        repriced.hourlyFils = 5000
        let changed = draft.revalidate(coach, latest: repriced, from: [slot], now: now)
        #expect(changed == .changedTerms && draft.opening == nil && draft.requestID != key)
        draft.opening = slot
        let expired = draft.revalidate(repriced, latest: repriced, from: [slot], now: slot.start)
        #expect(expired == .unavailable && draft.opening == nil)
        draft.opening = slot
        let taken = draft.revalidate(repriced, latest: repriced, from: [], now: now)
        #expect(taken == .unavailable && draft.opening == nil)
        #expect(draft.focus == "Recovery after a save")
    }

    @Test func aSessionLinksOnlyTheOtherParticipant() {
        let item = ConnectedBooking(id: "booking", coachUID: "coach", playerUID: "player", slotID: "slot",
            startEpoch: 1_900_000_800, minutes: 30, focus: "Spacing", status: "confirmed", createdAt: "")
        #expect(item.counterpart(for: "player") == "coach")
        #expect(item.counterpart(for: "coach") == "player")
        #expect(item.counterpart(for: "stranger") == nil)
        #expect(item.counterpart(for: "") == nil)
    }

    @Test func sessionLabelsRequireTheRightViewerAndSharedParticipant() {
        let id = "0929f62b-bbc6-4c84-832d-b9c92b0de746"
        let item = ConnectedBooking(id: id, coachUID: "coach-owner", playerUID: "player-owner", slotID: "slot",
            startEpoch: 1_900_000_800, minutes: 30, focus: "Spacing", status: "confirmed", createdAt: "")
        let catalog = FirebaseBookingService.Coach(id: "coach-owner", name: "PearlBoost", game: "Rocket League")
        let unrelated = FirebaseBookingService.Coach(id: "other", name: "Not this coach", game: "Rocket League")
        let label = (id: "player-owner", handle: "DunePilot")
        #expect(item.shortReference == "0929F6")
        #expect(item.participantTitle(for: "coach-owner", listing: catalog, player: label) == "Player · @DunePilot")
        #expect(item.participantTitle(for: "player-owner", listing: catalog, player: label) == "Coach · PearlBoost")
        #expect(item.participantTitle(for: "player-owner", listing: unrelated) == "Coach · Session 0929F6")
        #expect(item.participantTitle(for: "coach-owner") == "Player · Session 0929F6")
        for other in [("other", "DunePilot"), ("player-owner", "a"), ("player-owner", "DunePilot\n"),
                      ("player-owner", "player-owner"), ("player-owner", "invalid handle")] {
            let result = item.participantTitle(for: "coach-owner", player: other)
            #expect(result == "Player · Session 0929F6")
        }
        #expect(item.participantTitle(for: "unrelated", listing: catalog, player: label) == nil)
        #expect(item.participantTitle(for: "", listing: catalog, player: label) == nil)
        let invalid = ConnectedBooking(id: "old", coachUID: "same", playerUID: "same", slotID: "old",
            startEpoch: 1_900_000_800, minutes: 30, focus: "Spacing", status: "confirmed", createdAt: "")
        #expect(invalid.shortReference == nil)
        #expect(invalid.participantTitle(for: "same", listing: catalog, player: label) == nil)
        #expect(item.counterpart(for: "coach-owner") == "player-owner")
    }

    @Test func reviewRejectsChangedTermsUnavailableTimesAndMissingRatesButAllowsAnExplicitZero() {
        typealias Booking = FirebaseBookingService
        let now = Date(timeIntervalSince1970: 1_900_000_800)
        var offer = Booking.Coach(id: "coach", name: "Demo", game: "Rocket League", hourlyFils: 0, version: "v1")
        var slot = Booking.Opening(id: "1900001700", start: now.addingTimeInterval(900), minutes: 45, version: "a")
        let review = Booking.OfferSnapshot(viewer: "player", coach: offer, opening: slot)
        #expect(review.total == 0)
        #expect(review.isCurrent(listing: offer, opening: slot, now: now))
        #expect(!review.isCurrent(listing: offer, opening: nil, now: now))
        #expect(!review.isCurrent(listing: offer, opening: slot, now: slot.start))
        #expect(!Booking.OfferSnapshot(viewer: offer.id, coach: offer, opening: slot).isCurrent(listing: offer, opening: slot, now: now))
        var draft = Booking.Draft()
        draft.opening = slot
        draft.focus = "Protect the back post"
        let request = draft.requestID
        slot.version = "b"
        #expect(!review.isCurrent(listing: offer, opening: slot, now: now))
        draft.refresh(from: [slot])
        #expect(draft.opening == nil && draft.focus == "Protect the back post" && draft.requestID != request)
        slot.version = "a"
        offer.hourlyFils = 6000
        #expect(!review.isCurrent(listing: offer, opening: slot, now: now))
        offer.hourlyFils = 0
        offer.version = "v2"
        #expect(!review.isCurrent(listing: offer, opening: slot, now: now))
        offer.hourlyFils = nil
        let missing = Booking.OfferSnapshot(viewer: "player", coach: offer, opening: slot)
        #expect(missing.total == nil)
        #expect(!missing.isCurrent(listing: offer, opening: slot, now: now))
    }

    @Test func calendarFeedbackRequiresASavedConfirmationForTheSamePeopleAndSession() {
        func receipt(_ status: String, id: String = "booking", coach: String = "coach") -> ConnectedBooking {
            ConnectedBooking(id: id, coachUID: coach, playerUID: "player", slotID: "time", startEpoch: 1_900_000_800,
                             minutes: 45, focus: "Aim", status: status, createdAt: "")
        }
        let request = receipt("requested")
        let accepted = receipt("confirmed")
        let earlier = request.start.addingTimeInterval(-1)
        #expect(accepted.newlyConfirmed(since: request))
        #expect(!accepted.newlyConfirmed(since: accepted))
        #expect(!accepted.newlyConfirmed(since: receipt("requested", id: "another")))
        #expect(!accepted.newlyConfirmed(since: receipt("requested", coach: "another")))
        #expect(!receipt("cancelled").newlyConfirmed(since: request))
        #expect(request.statusLabel(at: earlier) == "Pending coach confirmation")
        #expect(request.statusLabel(at: request.start) == "Request expired")
        #expect(ConnectedBooking.Scope.upcoming.includes(accepted, now: accepted.start))
        #expect(!ConnectedBooking.Scope.upcoming.includes(request, now: request.start))
        #expect(!ConnectedBooking.Scope.upcoming.includes(receipt("cancelled"), now: earlier))
        #expect(ConnectedBooking.Scope.all.includes(receipt("cancelled"), now: earlier))
        #expect(ConnectedBooking.Scope.past.includes(accepted, now: accepted.end))
    }

    @Test func ratesUseWholeFilsAndProrateWithoutFloatingPointRounding() {
        #expect(FirebaseBookingService.rateFils("8.250") == 8250)
        #expect(FirebaseBookingService.rateFils("٨٫٢٥") == 8250)
        #expect(FirebaseBookingService.rateFils("0") == 0)
        for bad in ["", "-1", "2.0001", "1,2.3", "too much"] {
            #expect(FirebaseBookingService.rateFils(bad) == nil)
        }
        #expect(FirebaseBookingService.quote(hourlyFils: 8250, minutes: 45) == 6187)
    }

    @Test func dayBoundaryAndMilestonesUseRealSessionIDsAndCompletedCoachMinutes() throws {
        func booking(_ id: String, coach: String = "coach-a", status: String = "completed") -> ConnectedBooking {
            ConnectedBooking(id: id, coachUID: coach, playerUID: "player", slotID: "slot", startEpoch: 1_900_000_800,
                             minutes: 45, focus: "Review", status: status, createdAt: "")
        }
        let done = booking("one")
        let inputs = [done, done, booking("two"), booking("pending", status: "confirmed"), booking("away", coach: "coach-b")]
        #expect(ConnectedBooking.completedMinutes(for: "coach-a", sessions: inputs) == [45, 45])
        #expect(done.overlaps(DateInterval(start: done.start.addingTimeInterval(1800), duration: 3600)))
        #expect(!done.overlaps(DateInterval(start: done.end, duration: 3600)))
        #expect(!done.overlaps(DateInterval(start: done.start.addingTimeInterval(-3600), duration: 3600)))
    }

    @Test func pickerRoundsVisibleMinutesRatherThanInvisibleSeconds() {
        let boundary = Date(timeIntervalSince1970: 1_900_000_800)
        for seconds: Double in [0, 0.5, 59, 59.99] {
            #expect(FirebaseBookingService.publicationStart(boundary.addingTimeInterval(seconds)) == boundary)
        }
        for seconds: Double in [60, 899, 900] {
            #expect(FirebaseBookingService.publicationStart(boundary.addingTimeInterval(seconds)) == boundary.addingTimeInterval(900))
        }
    }

    @Test func staleDecisionRequiresAConfirmedChangeAndCannotCrossAccounts() async throws {
        let id = UUID().uuidString
        var revision = "v1"
        var readStatus = 200
        var reads = 0
        var interrupt = false
        var session: FirebaseIdentityService?
        let account = FirebaseIdentityService(configuration: .emulator) { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("accounts:signInWithPassword") {
                return (Data(#"{"localId":"player","idToken":"fixture"}"#.utf8), 200)
            }
            if path.hasSuffix(":commit") {
                if interrupt { session?.signOut() }
                return (Data(), 403)
            }
            reads += 1
            let doc = """
            {"name":"projects/demo-nexus/databases/(default)/documents/bookings/\(id)","updateTime":"\(revision)",
             "fields":{"coachUID":{"stringValue":"coach"},"playerUID":{"stringValue":"player"},
             "slotID":{"stringValue":"1900000800"},"startEpoch":{"integerValue":"1900000800"},
             "minutes":{"integerValue":"30"},"focus":{"stringValue":"Review"},"status":{"stringValue":"confirmed"},
             "createdAt":{"timestampValue":"2026-12-12T15:00:00Z"}}}
            """
            return (Data(doc.utf8), readStatus)
        }
        session = account
        defer { session = nil }
        _ = try await account.signIn(email: "player@example.test", password: "local-fixture")
        let service = FirebaseBookingService(account: account)
        let original = try await service.booking(id: id)
        await #expect(throws: BookingServiceIssue.denied) { _ = try await service.change(original, to: .cancel) }
        revision = "v2"
        await #expect(throws: BookingServiceIssue.sessionChanged) { _ = try await service.change(original, to: .cancel) }
        readStatus = 503
        await #expect(throws: BookingServiceIssue.unavailable) { _ = try await service.change(original, to: .cancel) }
        let before = reads
        interrupt = true
        await #expect(throws: CancellationError.self) { _ = try await service.change(original, to: .cancel) }
        #expect(account.identity == nil && reads == before)
    }

    @Test func lostReleaseAcknowledgementCannotConfirmADifferentReservation() async throws {
        let id = UUID().uuidString
        var epoch = 1_900_000_800
        let account = FirebaseIdentityService(configuration: .emulator) { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("accounts:signInWithPassword") {
                return (Data(#"{"localId":"player","idToken":"fixture"}"#.utf8), 200)
            }
            if path.hasSuffix(":commit") { return (Data(), 503) }
            let doc = """
            {"name":"projects/demo-nexus/databases/(default)/documents/bookings/\(id)","updateTime":"v3",
             "fields":{"coachUID":{"stringValue":"coach"},"playerUID":{"stringValue":"player"},
             "slotID":{"stringValue":"\(epoch)"},"startEpoch":{"integerValue":"\(epoch)"},
             "minutes":{"integerValue":"30"},"focus":{"stringValue":"Review"},"status":{"stringValue":"confirmed"},
             "createdAt":{"timestampValue":"2026-12-12T15:00:00Z"}}}
            """
            return (Data(doc.utf8), 200)
        }
        _ = try await account.signIn(email: "player@example.test", password: "local-fixture")
        let service = FirebaseBookingService(account: account)
        let held = ConnectedBooking(id: id, coachUID: "coach", playerUID: "player", slotID: String(epoch),
            startEpoch: epoch, minutes: 30, focus: "Review", status: "confirmed", createdAt: "2026-12-12T15:00:00Z",
            version: "v2", previousStart: epoch - 3600, previousMinutes: 30)
        let released = try await service.finishReschedule(held)
        #expect(released.previousStart == nil && released.isSameSession(as: held))
        epoch += 3600
        await #expect(throws: BookingServiceIssue.sessionChanged) { _ = try await service.finishReschedule(held) }
    }

    @Test func idempotentRetryReturnsOriginalBookingAndContestedSlotFailsCleanly() async throws {
        let requestID = UUID()
        let start = Date(timeIntervalSince1970: 1_900_000_800)
        var commitCount = 0
        let account = FirebaseIdentityService(configuration: .emulator) { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("accounts:signInWithPassword") {
                return (Data(#"{"localId":"player-a","idToken":"e30.e30.sig","refreshToken":"r","expiresIn":"3600"}"#.utf8), 200)
            }
            if url.hasSuffix(":commit") {
                commitCount += 1
                if commitCount == 3 { return (Data(), 503) }
                if commitCount == 1 {
                    return (Data(#"{"commitTime":"2026-12-12T15:00:00Z"}"#.utf8), 200)
                }
                return (Data(#"{"error":{"status":"ALREADY_EXISTS"}}"#.utf8), 409)
            }
            if url.hasSuffix("/bookings/\(requestID.uuidString)") {
                let doc = """
                {"name":"projects/demo-nexus/databases/(default)/documents/bookings/\(requestID.uuidString)","fields":{"coachUID":{"stringValue":"coach-1"},"playerUID":{"stringValue":"player-a"},"slotID":{"stringValue":"slot-1"},"startEpoch":{"integerValue":"1900000800"},"minutes":{"integerValue":"30"},"hourlyFils":{"integerValue":"6000"},"priceFils":{"integerValue":"3000"},"focus":{"stringValue":"Retakes"},"status":{"stringValue":"requested"},"createdAt":{"timestampValue":"2026-12-12T15:00:00Z"}}}
                """
                return (Data(doc.utf8), 200)
            }
            return (Data(#"{"error":{"status":"NOT_FOUND"}}"#.utf8), 404)
        }
        _ = try await account.signIn(email: "a@example.test", password: "password123")
        let service = FirebaseBookingService(account: account)

        await #expect(throws: BookingServiceIssue.invalidInput("Choose a valid coaching offer.")) {
            _ = try await service.reserve(requestID: requestID, coachUID: "coach-1", slotID: "slot-1",
                                          start: start, minutes: 30, focus: "Retakes")
        }
        #expect(commitCount == 0)
        let first = try await service.reserve(requestID: requestID, coachUID: "coach-1", slotID: "slot-1", start: start, minutes: 30, focus: "Retakes", hourlyFils: 6000)
        #expect(!first.replayed && first.booking.playerUID == "player-a")

        let retry = try await service.reserve(requestID: requestID, coachUID: "coach-1", slotID: "slot-1", start: start, minutes: 30, focus: "Retakes", hourlyFils: 6000)
        #expect(retry.replayed && retry.booking == first.booking)
        let afterDisconnect = try await service.reserve(requestID: requestID, coachUID: "coach-1", slotID: "slot-1",
                                                        start: start, minutes: 30, focus: "Retakes", hourlyFils: 6000)
        #expect(afterDisconnect.replayed && afterDisconnect.booking == first.booking)
        await #expect(throws: BookingServiceIssue.requestConflict) {
            _ = try await service.reserve(requestID: requestID, coachUID: "coach-1", slotID: "slot-1",
                                          start: start, minutes: 30, focus: "Retakes", hourlyFils: 0)
        }

        await #expect(throws: BookingServiceIssue.slotUnavailable) {
            _ = try await service.reserve(requestID: UUID(), coachUID: "coach-1", slotID: "slot-1", start: start, minutes: 30, focus: "Race", hourlyFils: 6000)
        }
    }
}
