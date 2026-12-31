import Foundation
import Testing
import EmulatorTestSupport
@testable import NexusDiscoveryCore

@Suite @MainActor
struct ConnectedPracticeSessionTests {
    @Test func invalidBookingIDIsRejectedBeforeRequest() async throws {
        let account = FirebaseIdentityService(configuration: .emulator) { _ in
            Issue.record("Invalid booking ID reached the transport")
            return (Data(), 400)
        }
        let service = FirebasePracticePlanService(account: account)
        await #expect(throws: SessionPracticeIssue.invalidData) {
            try await service.load(bookingID: "another/session")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_PRACTICE_FIXTURE"] != nil), LocalFirebase())
    func confirmedBookingSharesOrderedDrillsOnlyWithItsParticipants() async throws {
        struct Credentials: Decodable { let email, password: String }
        struct Fixture: Decodable { let coach, otherCoach: Credentials }
        let value = try #require(ProcessInfo.processInfo.environment["NEXUS_PRACTICE_FIXTURE"])
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(value.utf8))
        let coach = FirebaseIdentityService(configuration: .emulator)
        let player = FirebaseIdentityService(configuration: .emulator)
        let otherCoach = FirebaseIdentityService(configuration: .emulator)
        let coachID = try await coach.signIn(email: fixture.coach.email, password: fixture.coach.password)
        _ = try await otherCoach.signIn(email: fixture.otherCoach.email, password: fixture.otherCoach.password)
        let playerEmail = UUID().uuidString + "@example.test"
        let password = UUID().uuidString
        _ = try await player.register(email: playerEmail, password: password)
        let coachBookings = FirebaseBookingService(account: coach)
        let playerBookings = FirebaseBookingService(account: player)
        let prefs = FirebasePrivatePreferences(account: player)
        let base = try await prefs.load()
        let chosen = try await prefs.save(SquadPreferences(personalized: true, favouriteGame: "VALORANT"), basedOn: base)
        let listings = try await playerBookings.coaches()
        let filtered = chosen.squad.coaches(listings, viewer: player.identity!.userID)
        #expect(filtered.first?.game == "VALORANT")
        #expect(filtered.contains { $0.id == coachID.userID })
        let start = Date(timeIntervalSince1970: ceil((Date().timeIntervalSince1970 + 86_400) / 900) * 900)
        try await coachBookings.publish(start: start, minutes: 30)
        let opening = try #require(try await playerBookings.openings(coach: coachID.userID).first { $0.start == start })
        let initial = try #require(listings.first { $0.id == coachID.userID })
        let offer = try await coachBookings.saveOffer(initial, headline: "Movement and retakes", hourlyFils: 8000)
        // Two independent one-hour slots in a single player read exercise
        // the emulator's actual per-request permission and lookup budgets.
        let later = [start.addingTimeInterval(7200), start.addingTimeInterval(14400), start.addingTimeInterval(21600)]
        for time in later { try await coachBookings.publish(start: time, minutes: 60) }
        let playerSlots = try await playerBookings.openings(coach: coachID.userID)
        let ownSlots = try await coachBookings.openings(coach: coachID.userID)
        #expect(playerSlots.map(\.start) == [start] + later && ownSlots == playerSlots)
        for slot in ownSlots where later.contains(slot.start) { try await coachBookings.withdraw(opening: slot) }
        let original = FirebaseBookingService.OfferSnapshot(viewer: player.identity!.userID, coach: offer, opening: opening)
        #expect(try await playerBookings.nextOpening(coach: coachID.userID) == opening)
        let request = UUID()
        let updatedOffer = try await coachBookings.saveOffer(offer, headline: "Retakes for duos", hourlyFils: 9000)
        let acknowledged = try await coachBookings.saveOffer(offer, headline: "Retakes for duos", hourlyFils: 9000)
        #expect(acknowledged == updatedOffer)
        await #expect(throws: BookingServiceIssue.self) {
            _ = try await coachBookings.saveOffer(offer, headline: "Outdated offer", hourlyFils: 4000)
        }
        #expect(try await playerBookings.coach(id: coachID.userID) == updatedOffer)
        await #expect(throws: BookingServiceIssue.rateChanged) {
            _ = try await playerBookings.reserve(requestID: request, coachUID: coachID.userID, slotID: opening.id,
                start: start, minutes: 30, focus: "Coordinate retake timing", hourlyFils: 8000, reviewing: original)
        }
        let revisedQuote = FirebaseBookingService.OfferSnapshot(viewer: player.identity!.userID, coach: updatedOffer, opening: opening)
        try await coachBookings.editOpening(opening, start: start, minutes: 45)
        await #expect(throws: BookingServiceIssue.slotUnavailable) {
            _ = try await playerBookings.reserve(requestID: request, coachUID: coachID.userID, slotID: opening.id,
                start: start, minutes: 30, focus: "Coordinate retake timing", hourlyFils: 9000, reviewing: revisedQuote)
        }
        let replacement = try #require(try await playerBookings.nextOpening(coach: coachID.userID))
        try await coachBookings.editOpening(replacement, start: start, minutes: 30)
        let fresh = try #require(try await playerBookings.nextOpening(coach: coachID.userID))
        let review = FirebaseBookingService.OfferSnapshot(viewer: player.identity!.userID, coach: updatedOffer, opening: fresh)
        let reservation = try await playerBookings.reserve(requestID: request, coachUID: coachID.userID,
            slotID: opening.id, start: start, minutes: 30, focus: "Coordinate retake timing", hourlyFils: 9000, reviewing: review)
        #expect(!reservation.replayed && reservation.booking.priceFils == 4500)
        #expect(try await playerBookings.nextOpening(coach: coachID.userID) == nil)
        let again = try await playerBookings.reserve(requestID: request, coachUID: coachID.userID,
            slotID: opening.id, start: start, minutes: 30, focus: "Coordinate retake timing", hourlyFils: 9000, reviewing: review)
        #expect(again.replayed && again.booking == reservation.booking)
        let id = reservation.booking.id
        let autoPlan = FirebasePracticePlanService(account: coach)
        let playerPlan = FirebasePracticePlanService(account: player)
        let outsiderPlan = FirebasePracticePlanService(account: otherCoach)
        let drills = ConnectedPracticePlan(title: "Retake", game: "VALORANT", objective: "Coordinate the entry",
                                          steps: ["Call the entry", "Trade the first duel"], debrief: "Which cue worked?")
        #expect(try await playerPlan.load(bookingID: id) == nil)
        await #expect(throws: SessionPracticeIssue.denied) { try await autoPlan.save(drills, bookingID: id, replacing: nil) }
        let confirmed = try await coachBookings.change(reservation.booking, to: .confirm)
        let repeated = try await coachBookings.change(reservation.booking, to: .confirm)
        #expect(repeated == confirmed && confirmed.isSameSession(as: reservation.booking))
        await #expect(throws: BookingServiceIssue.sessionChanged) {
            _ = try await coachBookings.change(reservation.booking, to: .decline, reason: "That time is no longer available")
        }
        #expect(try await playerBookings.booking(id: id) == confirmed)
        let first = try await autoPlan.save(drills, bookingID: id, replacing: nil)
        #expect(first.plan == drills)
        player.signOut()
        _ = try await player.signIn(email: playerEmail, password: password)
        #expect(try await playerBookings.booking(id: id).status == "confirmed")
        #expect(try await playerPlan.load(bookingID: id) == first)
        await #expect(throws: SessionPracticeIssue.denied) { try await playerPlan.remove(bookingID: id, version: first.version) }
        await #expect(throws: SessionPracticeIssue.denied) { try await outsiderPlan.load(bookingID: id) }
        await #expect(throws: SessionPracticeIssue.denied) { try await outsiderPlan.save(drills, bookingID: id, replacing: first.version) }
        let revised = ConnectedPracticePlan(title: "Warm-up", game: drills.game, objective: drills.objective,
                                            steps: ["Rehearse the call", "Rotate on the cue"], debrief: drills.debrief)
        await #expect(throws: SessionPracticeIssue.denied) {
            try await playerPlan.save(revised, bookingID: id, replacing: first.version)
        }
        let second = try await autoPlan.save(revised, bookingID: id, replacing: first.version)
        #expect(second.version != first.version)
        await #expect(throws: SessionPracticeIssue.changed) {
            try await autoPlan.save(drills, bookingID: id, replacing: first.version)
        }
        #expect(try await autoPlan.load(bookingID: id) == second)
        #expect(try await playerPlan.load(bookingID: id) == second)
        player.signOut()
        _ = try await player.signIn(email: playerEmail, password: password)
        #expect(try await playerPlan.load(bookingID: id) == second)
        await #expect(throws: SessionPracticeIssue.denied) { try await outsiderPlan.load(bookingID: id) }
        await #expect(throws: SessionPracticeIssue.changed) { try await autoPlan.remove(bookingID: id, version: first.version) }
        #expect(try await playerPlan.load(bookingID: id)?.plan == revised)
        try await autoPlan.remove(bookingID: id, version: second.version)
        #expect(try await playerPlan.load(bookingID: id) == nil)
        _ = try await autoPlan.save(drills, bookingID: id, replacing: nil)
        _ = try await playerBookings.change(confirmed, to: .cancel)
        let archived = try #require(try await playerPlan.load(bookingID: id))
        #expect(archived.plan == drills)
        await #expect(throws: SessionPracticeIssue.denied) { try await autoPlan.save(revised, bookingID: id, replacing: archived.version) }
    }
}
