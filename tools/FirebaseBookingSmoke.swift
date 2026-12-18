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
            try await coach.withdraw(opening: available)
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
    }
}
