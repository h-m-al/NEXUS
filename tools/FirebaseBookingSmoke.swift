import Foundation

@main
struct FirebaseBookingSmoke {
    struct CheckFailed: Error { let description: String }
    static func check(_ ok: Bool, _ description: String) throws {
        guard ok else { throw CheckFailed(description: description) }
        print("PASS " + description)
    }

    @MainActor static func main() async throws {
        let env = ProcessInfo.processInfo.environment
        func required(_ name: String) throws -> String {
            guard let value = env[name] else { throw CheckFailed(description: "Missing " + name) }
            return value
        }
        let coachAccount = FirebaseIdentityService(configuration: .emulator)
        let playerAccount = FirebaseIdentityService(configuration: .emulator)
        let otherAccount = FirebaseIdentityService(configuration: .emulator)
        let coachIdentity = try await coachAccount.signIn(email: required("NEXUS_COACH_EMAIL"), password: required("NEXUS_COACH_PASSWORD"))
        let playerMail = try required("NEXUS_PLAYER_EMAIL"), password = try required("NEXUS_PLAYER_PASSWORD")
        _ = try await playerAccount.signIn(email: playerMail, password: password)
        _ = try await otherAccount.signIn(email: required("NEXUS_OTHER_EMAIL"), password: required("NEXUS_OTHER_PASSWORD"))
        let coach = FirebaseBookingService(account: coachAccount), player = FirebaseBookingService(account: playerAccount)
        let other = FirebaseBookingService(account: otherAccount), uid = coachIdentity.userID
        let historical = try await coach.booking(id: required("NEXUS_HISTORICAL_BOOKING"))
        let completed = try await coach.change(historical, to: .complete)
        let replay = try await coach.change(historical, to: .complete)
        let freshSessions = try await coach.sessions(asCoach: true)
        let seenByPlayer = try await player.booking(id: completed.id)
        try check(completed.status == "completed" && completed == replay && seenByPlayer == completed,
                  "The player sees the coach complete an elapsed session")
        try check(ConnectedBooking.completedMinutes(for: uid, sessions: freshSessions) == [45],
                  "Replaying completion counts once toward coaching achievements")
        let review = try await player.rate(completed, stars: 5, feedback: "The recovery drill helped.")
        let repeatedReview = try await player.rate(completed, stars: 5, feedback: "The recovery drill helped.")
        let coachFeedback = try await coach.booking(id: completed.id)
        try check(review == repeatedReview && coachFeedback.rating == 5 && coachFeedback.feedback == review.feedback,
                  "A player rates a completed session once and the coach receives the private feedback")
        let start = Date(timeIntervalSince1970: ceil(Date.now.addingTimeInterval(86400).timeIntervalSince1970 / 900) * 900)
        try await coach.publish(start: start, minutes: 60)
        try check(try await player.coaches().contains { $0.id == uid }, "Player finds the approved coach in the marketplace")
        guard let slot = try await player.openings(coach: uid).first(where: { $0.start == start }) else {
            throw CheckFailed(description: "Published opening missing")
        }
        let overlap = start.addingTimeInterval(1800)
        try await coach.publish(start: overlap, minutes: 30)
        try await other.publish(start: overlap, minutes: 30)
        let request = UUID()
        let result = try await player.reserve(requestID: request, coachUID: uid, slotID: slot.id, start: start, minutes: slot.minutes, focus: "VOD review")
        let again = try await player.reserve(requestID: request, coachUID: uid, slotID: slot.id, start: start, minutes: slot.minutes, focus: "VOD review")
        try check(result.booking.status == "requested" && again.replayed && result.booking == again.booking, "Player requests a published hour and retry returns the same receipt")
        guard let pending = try await coach.sessions(asCoach: true).first(where: { $0 == result.booking }) else {
            throw CheckFailed(description: "Coach did not receive the request")
        }
        try check(try await other.openings(coach: uid).isEmpty,
                  "The overlapping opening disappears for a different prospect")
        let otherUID = try required("NEXUS_OTHER_UID")
        try check(try await coach.openings(coach: otherUID).isEmpty,
                  "A verified coach cannot choose another lesson during their own teaching hour")
        let accepted = try await coach.change(pending, to: .confirm)
        playerAccount.signOut()
        _ = try await playerAccount.signIn(email: playerMail, password: password)
        let playerSessions = try await player.sessions(asCoach: false), coachSessions = try await coach.sessions(asCoach: true)
        try check(accepted.status == "confirmed" && playerSessions.contains(accepted) && coachSessions.contains(accepted),
                  "After fresh sign-in, coach and player see the same confirmed session, time and focus")
        do {
            _ = try await other.booking(id: accepted.id)
            throw CheckFailed(description: "Unrelated account saw a booking")
        } catch BookingServiceIssue.denied {}
        try check(try await other.sessions(asCoach: false).isEmpty, "Unrelated account cannot see either participant’s session")
        let alternativeStart = start.addingTimeInterval(3 * 3600)
        try await coach.publish(start: alternativeStart, minutes: 30)
        var staleDraft = FirebaseBookingService.Draft()
        staleDraft.opening = slot
        staleDraft.focus = "Practise rotation timing"
        let originalID = staleDraft.requestID
        do {
            _ = try await other.reserve(requestID: originalID, coachUID: uid, slotID: slot.id,
                                        start: slot.start, minutes: slot.minutes, focus: staleDraft.focus)
            throw CheckFailed(description: "A taken slot accepted another booking")
        } catch BookingServiceIssue.slotUnavailable {
            let alternatives = try await other.openings(coach: uid)
            staleDraft.refresh(from: alternatives)
            try check(staleDraft.opening == nil && staleDraft.focus == "Practise rotation timing",
                      "A taken opening clears the choice and preserves the training focus")
            guard let available = alternatives.first(where: { $0.start == alternativeStart }) else {
                throw CheckFailed(description: "Missing alternate opening")
            }
            staleDraft.opening = available
            let replacement = try await other.reserve(requestID: staleDraft.requestID, coachUID: uid, slotID: available.id,
                                                       start: available.start, minutes: available.minutes, focus: staleDraft.focus)
            try check(replacement.booking.focus == staleDraft.focus && staleDraft.requestID != originalID,
                      "The other player can book an alternative as a separate request")
            _ = try await other.change(replacement.booking, to: .cancel)
            guard let released = try await coach.openings(coach: uid).first(where: { $0.id == available.id }) else {
                throw CheckFailed(description: "Released opening missing")
            }
            try await coach.withdraw(opening: released)
        }
        let cancelled = try await player.change(accepted, to: .cancel)
        let reopened = try await other.openings(coach: uid)
        try check(cancelled.status == "cancelled" && reopened.contains(slot), "Player cancellation reopens the full hour")
        try check(reopened.contains { $0.start == overlap } && reopened.count == 2,
                  "Cancellation restores both published openings, including the overlapping half-hour")
        let studySlot = try await coach.openings(coach: otherUID).first
        guard let studySlot else { throw CheckFailed(description: "Coach’s learning time did not reopen") }
        let study = try await coach.reserve(requestID: UUID(), coachUID: otherUID, slotID: studySlot.id,
                                            start: studySlot.start, minutes: studySlot.minutes, focus: "Learn rotations")
        try check(try await player.openings(coach: uid).isEmpty,
                  "Players do not see a coach’s teaching openings overlapping their private learning session")
        _ = try await coach.change(study.booking, to: .cancel)
        let next = try await other.reserve(requestID: UUID(), coachUID: uid, slotID: slot.id, start: start, minutes: 60, focus: "Aim training")
        try check(next.booking.id != accepted.id && next.booking.status == "requested", "Another player can book the released time")
        let original = try await coach.change(next.booking, to: .confirm)
        let plan = ConnectedPracticePlan(title: "Rotations", game: "Rocket League", objective: "Recover to goal",
                                         steps: ["Watch the replay", "Repeat the recovery"], debrief: "Which route saved time?")
        let assigned = try await FirebasePracticePlanService(account: coachAccount).save(plan, bookingID: original.id, replacing: nil)
        let fullHour = start.addingTimeInterval(7200)
        try await coach.publish(start: fullHour, minutes: 60)
        let later = try await other.openings(coach: uid, replacing: original).first { $0.start == fullHour }
        guard let later else { throw CheckFailed(description: "No hour available to move") }
        let rival = try await player.reserve(requestID: UUID(), coachUID: uid, slotID: later.id, start: later.start,
                                             minutes: later.minutes, focus: "Someone else")
        do {
            _ = try await other.reschedule(original, to: later)
            throw CheckFailed(description: "Busy hour displaced the original session")
        } catch BookingServiceIssue.slotUnavailable {}
        try check(try await coach.booking(id: original.id) == original, "A taken replacement keeps the original confirmation and time")
        _ = try await player.change(rival.booking, to: .cancel)
        let held = try await other.holdReschedule(original, to: later)
        try check(held.id == original.id && held.start == fullHour && held.previousStart == original.startEpoch
                  && held.status == "requested" && held.focus == original.focus,
                  "A player moves the same receipt and focus to a new hour awaiting coach confirmation")
        let resumed = try await coach.finishReschedule(try await coach.booking(id: held.id))
        try check(resumed.previousStart == nil && resumed.start == fullHour && resumed.id == original.id,
                  "The other participant finishes releasing the old time after an interrupted move")
        let availableAgain = try await player.openings(coach: uid)
        try check(availableAgain.contains(slot), "An unrelated player can choose the released hour")
        let overlappingStart = fullHour.addingTimeInterval(900)
        try await coach.publish(start: overlappingStart, minutes: 60)
        guard let overlapping = try await coach.openings(coach: uid, replacing: resumed).first(where: { $0.start == overlappingStart }) else {
            throw CheckFailed(description: "Partly overlapping replacement missing")
        }
        let moved = try await coach.reschedule(resumed, to: overlapping)
        try check(moved.previousStart == nil && moved.status == "confirmed" && moved.id == original.id
                  && moved.start == overlappingStart && moved.focus == original.focus,
                  "The assigned coach confirms an overlapping full-hour move while keeping occupied quarters")
        let savedPlan = try await FirebasePracticePlanService(account: otherAccount).load(bookingID: moved.id)
        try check(savedPlan == assigned, "The rescheduled player retains the exact practice plan and drill order")
        let latest = try await other.booking(id: original.id)
        try check(latest == moved, "Both accounts read the same rescheduled receipt")
        do {
            _ = try await coach.change(original, to: .cancel)
            throw CheckFailed(description: "A stale cancellation changed the new time")
        } catch BookingServiceIssue.slotUnavailable {} catch BookingServiceIssue.denied {}
        do {
            _ = try await player.reschedule(moved, to: slot)
            throw CheckFailed(description: "Unrelated account moved the session")
        } catch BookingServiceIssue.denied {}

        let baseOffer = try await coach.coach(id: uid)
        let oldOffer = try await coach.saveOffer(baseOffer, headline: "Replay timing", hourlyFils: 8250)
        let quoteStart = start.addingTimeInterval(6 * 3600)
        try await coach.publish(start: quoteStart, minutes: 45)
        let quoteSlot = FirebaseBookingService.Opening(id: String(Int(quoteStart.timeIntervalSince1970)), start: quoteStart, minutes: 45)
        let displayed = try await player.coaches().first { $0.id == uid }
        try check(displayed?.headline == "Replay timing" && displayed?.hourlyFils == 8250,
                  "A verified coach’s offer and BD rate appear in the player's marketplace")
        let latestOffer = try await coach.saveOffer(oldOffer, headline: "Replay and decision review", hourlyFils: 9000)
        do {
            _ = try await player.reserve(requestID: UUID(), coachUID: uid, slotID: quoteSlot.id, start: quoteStart,
                                         minutes: 45, focus: "Pricing", hourlyFils: displayed?.hourlyFils)
            throw CheckFailed(description: "A stale price was accepted")
        } catch BookingServiceIssue.rateChanged {}
        let current = try await player.coach(id: uid)
        let priced = try await player.reserve(requestID: UUID(), coachUID: uid, slotID: quoteSlot.id, start: quoteStart,
                                             minutes: 45, focus: "Pricing", hourlyFils: current.hourlyFils).booking
        try check(priced.priceFils == 6750 && priced.hourlyFils == 9000, "Both parties have an agreed 45-minute BD 6.750 quote")
        _ = try await coach.saveOffer(latestOffer, headline: "Replay and decision review", hourlyFils: 12000)
        let retainedPrice = try await coach.booking(id: priced.id)
        try check(retainedPrice.priceFils == 6750 && retainedPrice.hourlyFils == 9000, "Later offer changes preserve an existing booking price")
        let shortStart = quoteStart.addingTimeInterval(7200)
        try await coach.publish(start: shortStart, minutes: 30)
        let shorter = FirebaseBookingService.Opening(id: String(Int(shortStart.timeIntervalSince1970)), start: shortStart, minutes: 30)
        let adjusted = try await player.reschedule(priced, to: shorter)
        try check(adjusted.priceFils == 4500 && adjusted.hourlyFils == 9000,
                  "Rescheduling to 30 minutes uses the agreed hourly rate on the same receipt")
        let declined = try await coach.change(adjusted, to: .decline)
        let playerDecision = try await player.booking(id: adjusted.id)
        try check(declined.status == "declined" && declined == playerDecision,
                  "A pending player sees the assigned coach's decline on the same receipt")
        let source = try await coach.openings(coach: uid).first { $0.start == shortStart }
        guard let source else { throw CheckFailed(description: "Declined opening was not released") }
        try await coach.editOpening(source, start: shortStart, minutes: 60)
        do {
            try await coach.editOpening(source, start: shortStart, minutes: 45)
            throw CheckFailed(description: "A stale availability edit overwrote the newer duration")
        } catch BookingServiceIssue.slotUnavailable {}
        guard let edited = try await player.openings(coach: uid).first(where: { $0.start == shortStart }) else {
            throw CheckFailed(description: "Updated opening disappeared")
        }
        try check(edited.minutes == 60, "Published duration changes appear in the player's calendar and stale edits are refused")
        do {
            try await coach.editOpening(edited, start: quoteStart, minutes: 45)
            throw CheckFailed(description: "Two published starts were overwritten")
        } catch BookingServiceIssue.slotUnavailable {} catch BookingServiceIssue.denied {}
        let safe = try await coach.openings(coach: uid).contains { $0.start == shortStart && $0.minutes == 60 }
        try check(safe, "Editing into an occupied opening preserves the starting window")
        let changedStart = shortStart.addingTimeInterval(10800)
        try await coach.editOpening(edited, start: changedStart, minutes: 60)
        let editedAgain = try await player.openings(coach: uid)
        try check(!editedAgain.contains { $0.start == shortStart } && editedAgain.contains { $0.start == changedStart },
                  "The player sees exactly the replacement published time")
    }
}
