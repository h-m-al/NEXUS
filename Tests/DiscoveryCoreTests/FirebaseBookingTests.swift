import Foundation
import Testing
@testable import NexusDiscoveryCore

@Suite @MainActor
struct FirebaseBookingTests {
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
                if commitCount == 1 {
                    return (Data(#"{"commitTime":"2026-12-12T15:00:00Z"}"#.utf8), 200)
                }
                return (Data(#"{"error":{"status":"ALREADY_EXISTS"}}"#.utf8), 409)
            }
            if url.hasSuffix("/bookings/\(requestID.uuidString)") {
                let doc = """
                {"name":"projects/demo-nexus/databases/(default)/documents/bookings/\(requestID.uuidString)","fields":{"coachUID":{"stringValue":"coach-1"},"playerUID":{"stringValue":"player-a"},"slotID":{"stringValue":"slot-1"},"startEpoch":{"integerValue":"1900000800"},"minutes":{"integerValue":"30"},"focus":{"stringValue":"Retakes"},"status":{"stringValue":"requested"},"createdAt":{"timestampValue":"2026-12-12T15:00:00Z"}}}
                """
                return (Data(doc.utf8), 200)
            }
            return (Data(#"{"error":{"status":"NOT_FOUND"}}"#.utf8), 404)
        }
        _ = try await account.signIn(email: "a@example.test", password: "password123")
        let service = FirebaseBookingService(account: account)

        let first = try await service.reserve(requestID: requestID, coachUID: "coach-1", slotID: "slot-1", start: start, minutes: 30, focus: "Retakes")
        #expect(!first.replayed && first.booking.playerUID == "player-a")

        let retry = try await service.reserve(requestID: requestID, coachUID: "coach-1", slotID: "slot-1", start: start, minutes: 30, focus: "Retakes")
        #expect(retry.replayed && retry.booking == first.booking)

        await #expect(throws: BookingServiceIssue.slotUnavailable) {
            _ = try await service.reserve(requestID: UUID(), coachUID: "coach-1", slotID: "slot-1", start: start, minutes: 30, focus: "Race")
        }
    }
}
