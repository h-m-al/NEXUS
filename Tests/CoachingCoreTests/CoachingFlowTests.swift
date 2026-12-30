import Foundation
import Testing
@testable import NexusCoachingCore
import NexusPlatformCore

@MainActor
private final class CoachingFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NexusCoachingTest-\(UUID().uuidString)")
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var file: URL { directory.appendingPathComponent("coaching.json") }
    func studio(_ role: String) -> CoachingStudio {
        CoachingStudio(personaID: role, fileURL: file, clock: { self.now })
    }
    func cleanup() { try? FileManager.default.removeItem(at: directory) }
}

// Most tests act on the latest visible version. Concurrent-edit tests keep the
// actual snapshots their respective screens displayed instead.
@MainActor
private extension CoachingStudio {
    func changeStatus(id: String, to status: CoachingStatus) throws {
        reload()
        guard let row = session(id) else { throw CoachingIssue.permission }
        try changeStatus(row, to: status)
    }

    func reschedule(id: String, to start: CoachingStart, minutes: Int) throws {
        reload()
        guard let row = session(id) else { throw CoachingIssue.permission }
        try reschedule(row, to: start, minutes: minutes)
    }
}

@Suite @MainActor
struct CoachingFlowTests {
    @Test func dashboardReflectsWorkBeyondRequests() {
        #expect(StudioAgenda.title(requests: 0, ready: 1, waiting: 0, scheduled: false) == "1 session to complete")
        #expect(StudioAgenda.title(requests: 2, ready: 1, waiting: 1, scheduled: true) == "3 items need attention")
        #expect(StudioAgenda.title(requests: 1, ready: 0, waiting: 0, scheduled: false) == "1 request to review")
        #expect(StudioAgenda.title(requests: 0, ready: 0, waiting: 1, scheduled: false) == "Waiting for player replies")
        #expect(StudioAgenda.title(requests: 0, ready: 0, waiting: 0, scheduled: true) == "Session scheduled")
        #expect(StudioAgenda.title(requests: 0, ready: 0, waiting: 0, scheduled: false) == "You’re up to date")
    }

    private let coachID = CoachingListing.studioID

    @Test func proposedTimeStaysUnreservedUntilAcceptedAndConflictsKeepOriginal() throws {
        let f = CoachingFixture(); defer { f.cleanup() }
        let player = f.studio("player"), coach = f.studio("coach")
        let choices = player.starts(for: coachID, minutes: 45)
        let first = try #require(choices.first), later = try #require(choices.last)
        let id = try player.request(coachID: coachID, start: first, minutes: 45, focus: "Retake")
        let receipt = try #require(player.session(id))
        let why = "Extra time to go through the replay"
        #expect(throws: CoachingIssue.invalidReason) { try coach.propose(receipt, to: later, minutes: 45, reason: " ") }
        #expect(throws: CoachingIssue.permission) { try coach.reschedule(receipt, to: later, minutes: 45) }
        #expect(throws: CoachingIssue.invalidReason) { try coach.propose(receipt, to: later, minutes: 45, reason: "........") }
        try coach.propose(receipt, to: later, minutes: 45, reason: why)
        player.reload()
        let pending = try #require(player.session(id))
        #expect(pending.start == receipt.start && pending.status == .requested && pending.proposal?.reason == why)
        #expect(!player.starts(for: coachID, minutes: 45).contains(first))
        #expect(throws: CoachingIssue.invalidState) { try coach.changeStatus(pending, to: .confirmed) }
        try player.closeProposal(pending)
        let original = try #require(player.session(id))
        #expect(original.start == receipt.start && original.proposal == nil)
        try coach.propose(original, to: later, minutes: 45, reason: why)
        let competitor = try player.request(coachID: coachID, start: later, minutes: 45, focus: "Review")
        let fresh = try #require(player.session(id))
        #expect(throws: CoachingIssue.bookingConflict) { try player.reschedule(fresh, to: later, minutes: 45) }
        #expect(player.session(id) == fresh)
        try player.changeStatus(id: competitor, to: .cancelled)
        try player.reschedule(fresh, to: later, minutes: 45)
        coach.reload()
        let agreed = try #require(coach.session(id))
        #expect(agreed.proposal == nil && agreed.status == .confirmed && agreed.start == later.date)
        #expect(player.starts(for: coachID, minutes: 45).contains(first))
    }

    @Test func onlyAssignedCoachCanDeclineWithAPlayerVisibleReason() throws {
        let f = CoachingFixture(); defer { f.cleanup() }
        let player = f.studio("player"), coach = f.studio("coach")
        let first = try #require(player.starts(for: coachID, minutes: 30).first)
        let id = try player.request(coachID: coachID, start: first, minutes: 30, focus: "Timing")
        let current = try #require(player.session(id))
        #expect(throws: CoachingIssue.permission) { try player.changeStatus(current, to: .declined, reason: "No replay available") }
        #expect(throws: CoachingIssue.invalidReason) { try coach.changeStatus(current, to: .declined, reason: "   ") }
        #expect(throws: CoachingIssue.permission) { try coach.changeStatus(current, to: .cancelled) }
        try coach.changeStatus(current, to: .declined, reason: "Please choose a longer session.")
        player.reload()
        #expect(player.session(id)?.declineReason == "Please choose a longer session.")
        #expect(player.starts(for: coachID, minutes: 30).contains(first))
    }

    @Test func coachSearchUsesProfileApprovalAndStableTies() throws {
        let f = CoachingFixture(); defer { f.cleanup() }
        let studio = f.studio("player")
        let approved = ["shadow": "Apex Legends"]
        let matched = studio.search("  ", game: "apex legends", preferences: NexusPreferences(games: ["Apex Legends"], language: "French"), approved: approved)
        #expect(matched.map(\.id) == ["ridge-runner", "reviewed/shadow"])
        #expect(matched.first?.match.reasons.contains("French language") == true)
        #expect(matched.last?.listing.reviewedApplication == true)
        #expect(studio.starts(for: "reviewed/shadow", minutes: 45).isEmpty)
        #expect(studio.search("faisal", game: nil, preferences: NexusPreferences(), approved: approved).map(\.id) == [coachID])
        let baseline = studio.search("", game: nil, preferences: NexusPreferences(enabled: false), approved: [:])
        #expect(baseline.map(\.id) == baseline.map(\.id).sorted())
        #expect(baseline.allSatisfy { $0.match.reasons.isEmpty })
    }

    @Test func fortyFiveMinutePriceAndBookingReachCoachAfterReopen() throws {
        let f = CoachingFixture(); defer { f.cleanup() }
        let player = f.studio("player")
        let time = try #require(player.starts(for: coachID, minutes: 45).first)
        let id = try player.request(coachID: coachID, start: time, minutes: 45, focus: "  Retake timing  ")
        let coach = f.studio("coach")
        let saved = try #require(coach.session(id))
        #expect(saved.status == .requested)
        #expect(saved.priceFils == 6_000)
        #expect(CoachingListing.amount(saved.priceFils) == "BD 6.000")
        #expect(saved.focus == "Retake timing")
        #expect(saved.start == time.date)
        try coach.changeStatus(id: id, to: .confirmed)
        #expect(f.studio("player").session(id)?.status == .confirmed)
    }

    @Test func playerConflictAcrossCoachesAndAdjacentTimes() throws {
        let f = CoachingFixture(); defer { f.cleanup() }
        let player = f.studio("player")
        let first = try #require(player.starts(for: coachID, minutes: 30).first)
        let other = try #require(player.starts(for: "pearl-boost", minutes: 30).first { $0.date == first.date })
        _ = try player.request(coachID: coachID, start: first, minutes: 30, focus: "Entry")
        #expect(throws: CoachingIssue.bookingConflict) { try player.request(coachID: "pearl-boost", start: other, minutes: 30, focus: "Rotations") }
        let adjacent = try #require(player.starts(for: "pearl-boost", minutes: 30).first { $0.date == first.date.addingTimeInterval(1800) })
        let second = try player.request(coachID: "pearl-boost", start: adjacent, minutes: 30, focus: "Second man")
        #expect(player.session(second)?.status == .confirmed)
        #expect(player.session(second)?.priceFils == 3_000)
    }

    @Test func simultaneousWindowsRevalidateAndCancelledTimeCanBeReused() throws {
        let f = CoachingFixture(); defer { f.cleanup() }
        let a = f.studio("player")
        let b = f.studio("player")
        let slot = try #require(a.starts(for: coachID, minutes: 60).first)
        let id = try a.request(coachID: coachID, start: slot, minutes: 60, focus: "One")
        #expect(throws: CoachingIssue.bookingConflict) { try b.request(coachID: coachID, start: slot, minutes: 60, focus: "Two") }
        try b.changeStatus(id: id, to: .cancelled)
        let replacement = try a.request(coachID: coachID, start: slot, minutes: 60, focus: "Retry")
        #expect(a.session(id)?.status == .cancelled)
        #expect(a.session(replacement)?.status == .requested)
    }

    @Test func rescheduleKeepsOriginalOnConflictAndRepricesSuccess() throws {
        let f = CoachingFixture(); defer { f.cleanup() }
        let player = f.studio("player")
        let times = player.starts(for: coachID, minutes: 30)
        let first = try #require(times.first)
        let second = try #require(times.first { $0.date == first.date.addingTimeInterval(1800) })
        let id = try player.request(coachID: coachID, start: first, minutes: 30, focus: "A")
        _ = try player.request(coachID: coachID, start: second, minutes: 30, focus: "B")
        let before = try Data(contentsOf: f.file)
        #expect(throws: CoachingIssue.bookingConflict) { try player.reschedule(id: id, to: second, minutes: 45) }
        #expect(try Data(contentsOf: f.file) == before)
        let later = try #require(player.starts(for: coachID, minutes: 45, replacing: id).last)
        try player.reschedule(id: id, to: later, minutes: 45)
        let changed = try #require(f.studio("player").session(id))
        #expect(changed.priceFils == 6000 && changed.minutes == 45 && changed.start == later.date)
        #expect(changed.status == .requested)
    }

    @Test func participantAndStateChecksPrecedeEveryMutation() throws {
        let f = CoachingFixture(); defer { f.cleanup() }
        let player = f.studio("player"), coach = f.studio("coach"), outsider = f.studio("admin")
        let slot = try #require(player.starts(for: coachID, minutes: 30).first)
        let id = try player.request(coachID: coachID, start: slot, minutes: 30, focus: "Goal")
        #expect(outsider.sessions.isEmpty)
        #expect(throws: CoachingIssue.permission) { try outsider.request(coachID: coachID, start: slot, minutes: 30, focus: "Goal") }
        #expect(throws: CoachingIssue.permission) { try outsider.changeStatus(try #require(player.session(id)), to: .cancelled) }
        #expect(throws: CoachingIssue.permission) { try outsider.reschedule(try #require(player.session(id)), to: slot, minutes: 60) }
        #expect(throws: CoachingIssue.permission) { try player.changeStatus(id: id, to: .confirmed) }
        #expect(throws: CoachingIssue.permission) { try player.publish(start: slot.date, minutes: 60) }
        #expect(throws: CoachingIssue.permission) { try player.withdraw(slotID: slot.slotID) }
        #expect(throws: CoachingIssue.invalidState) { try coach.changeStatus(id: id, to: .completed) }
        try coach.changeStatus(id: id, to: .confirmed)
        #expect(throws: CoachingIssue.invalidState) { try coach.changeStatus(id: id, to: .completed) }
        f.now = slot.date.addingTimeInterval(1800)
        try coach.changeStatus(id: id, to: .completed)
        #expect(throws: CoachingIssue.invalidState) { try coach.changeStatus(id: id, to: .completed) }
        #expect(throws: CoachingIssue.invalidState) { try player.changeStatus(id: id, to: .cancelled) }
    }

    @Test func acceptedReservationMovedByPlayerRequiresReapproval() throws {
        let f = CoachingFixture(); defer { f.cleanup() }
        let player = f.studio("player"), coach = f.studio("coach")
        let t = try #require(player.starts(for: coachID, minutes: 30).first)
        let id = try player.request(coachID: coachID, start: t, minutes: 30, focus: "Goal")
        try coach.changeStatus(id: id, to: .confirmed)
        let other = try #require(player.starts(for: coachID, minutes: 60, replacing: id).last)
        try player.reschedule(id: id, to: other, minutes: 60)
        #expect(f.studio("coach").session(id)?.status == .requested)
    }

    @Test func publishedWindowChecksOwnershipConflictsAndWithdrawals() throws {
        let f = CoachingFixture(); defer { f.cleanup() }
        let coach = f.studio("coach")
        let start = try #require(coach.windows(for: coachID).last?.end).addingTimeInterval(900)
        try coach.publish(start: start, minutes: 90)
        #expect(throws: CoachingIssue.slotConflict) { try coach.publish(start: start.addingTimeInterval(900), minutes: 30) }
        let player = f.studio("player")
        let t = try #require(player.starts(for: coachID, minutes: 30).first { $0.date == start })
        let id = try player.request(coachID: coachID, start: t, minutes: 30, focus: "New window")
        #expect(throws: CoachingIssue.bookingConflict) { try coach.withdraw(slotID: t.slotID) }
        try player.changeStatus(id: id, to: .cancelled)
        try coach.withdraw(slotID: t.slotID)
        #expect(throws: CoachingIssue.unavailable) { try player.request(coachID: coachID, start: t, minutes: 30, focus: "Stale") }
        #expect(f.studio("player").session(id)?.status == .cancelled)
        try coach.publish(start: start, minutes: 90)
    }

    @Test func invalidDurationStartAndFocusAreRejectedBeforeWrite() throws {
        let f = CoachingFixture(); defer { f.cleanup() }
        let player = f.studio("player")
        let t = try #require(player.starts(for: coachID, minutes: 30).first)
        #expect(throws: CoachingIssue.invalidTime) { try player.request(coachID: coachID, start: t, minutes: Int.max, focus: "One") }
        #expect(throws: CoachingIssue.invalidTime) {
            try player.request(coachID: coachID, start: CoachingStart(slotID: t.slotID, date: t.date.addingTimeInterval(1)), minutes: 30, focus: "One")
        }
        #expect(throws: CoachingIssue.invalidFocus) { try player.request(coachID: coachID, start: t, minutes: 30, focus: " \n") }
        #expect(throws: CoachingIssue.invalidFocus) { try player.request(coachID: coachID, start: t, minutes: 30, focus: String(repeating: "x", count: 161)) }
        f.now = t.date
        #expect(throws: CoachingIssue.invalidTime) { try player.request(coachID: coachID, start: t, minutes: 30, focus: "Past") }
        #expect(!FileManager.default.fileExists(atPath: f.file.path))
    }

    @Test func corruptArchiveIsRetainedThroughReadAndMutations() throws {
        let f = CoachingFixture(); defer { f.cleanup() }
        let player = f.studio("player")
        let t = try #require(player.starts(for: coachID, minutes: 30).first)
        _ = try player.request(coachID: coachID, start: t, minutes: 30, focus: "One")
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: f.file)) as? [String: Any])
        object["version"] = 99
        let damaged = try JSONSerialization.data(withJSONObject: object)
        try damaged.write(to: f.file)
        player.reload()
        #expect(player.loadError != nil)
        #expect(throws: CoachingIssue.invalidArchive) { try player.request(coachID: coachID, start: t, minutes: 30, focus: "Two") }
        #expect(try Data(contentsOf: f.file) == damaged)
    }

    @Test func validatorRejectsDuplicateSlotCorruptPriceAndOverlappingBookings() throws {
        let f = CoachingFixture(); defer { f.cleanup() }
        let seed = CoachingSchedule.sample(now: f.now)
        try CoachingSchedule.validate(seed)
        var duplicate = seed
        duplicate.slots.append(try #require(seed.slots.first))
        #expect(throws: CoachingIssue.invalidArchive) { try CoachingSchedule.validate(duplicate) }
        var wrongPrice = seed
        wrongPrice.bookings[0].priceFils += 1
        #expect(throws: CoachingIssue.invalidArchive) { try CoachingSchedule.validate(wrongPrice) }
        var overlap = seed
        let a = seed.bookings[0]
        overlap.bookings.append(CoachingBooking(id: "overlap", coachID: a.coachID, playerID: "player", slotID: a.slotID, start: a.start,
            minutes: 30, priceFils: 4000, focus: "Overlapping", created: a.created, updated: a.updated, status: .requested))
        #expect(throws: CoachingIssue.invalidArchive) { try CoachingSchedule.validate(overlap) }
        overlap.bookings[1].status = .cancelled
        try CoachingSchedule.validate(overlap)
    }

    @Test func achievementsFollowCompletedSessionsAndSurviveReload() throws {
        let f = CoachingFixture(); defer { f.cleanup() }
        let coach = f.studio("coach")
        #expect(CoachingMilestone.progress(bookings: coach.sessions).allSatisfy { !$0.earned })
        try coach.changeStatus(id: "practice-review", to: .completed)
        let earned = CoachingMilestone.progress(bookings: f.studio("coach").sessions)
        #expect(earned.filter(\.earned).map(\.id) == ["first"])
        #expect(earned.first { $0.id == "hours" }?.current == 45)
        #expect(CoachingMilestone.unlocked(completing: "practice-review", bookings: coach.sessions).map(\.id) == ["first"])
        #expect(CoachingMilestone.unlocked(completing: "other-session", bookings: coach.sessions).isEmpty)
        #expect(f.studio("player").session("practice-review") == nil)
    }

    @Test func daylightSavingDaysOfferOnlyRealAndDistinctQuarterHours() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let spring = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12)))
        let fall = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 12)))
        let springSlots = CoachingDates.quarterHours(on: spring, after: .distantPast, calendar: calendar)
        let fallSlots = CoachingDates.quarterHours(on: fall, after: .distantPast, calendar: calendar)
        #expect(springSlots.count == 92)
        #expect(!springSlots.contains { calendar.component(.hour, from: $0) == 2 })
        #expect(fallSlots.count == 100 && Set(fallSlots).count == 100)
        let early = fallSlots.filter { calendar.component(.hour, from: $0) == 1 && calendar.component(.minute, from: $0) == 30 }
        #expect(early.count == 2)
        #expect(Set(early.map { calendar.timeZone.secondsFromGMT(for: $0) }).count == 2)
        #expect(CoachingDates.quarterHours(on: fall, after: fall, calendar: calendar).allSatisfy { $0 > fall })
    }

    @Test func initialLoadingAndExpiredReservations() throws {
        let f = CoachingFixture(); defer { f.cleanup() }
        let studio = CoachingStudio(personaID: "player", fileURL: f.file, loadImmediately: false, clock: { f.now })
        #expect(!studio.hasLoaded && studio.sessions.isEmpty)
        studio.reload()
        #expect(studio.hasLoaded && studio.loadError == nil)
        let time = try #require(studio.starts(for: coachID, minutes: 30).first)
        let id = try studio.request(coachID: coachID, start: time, minutes: 30, focus: "Entry")
        let entry = try #require(studio.session(id))
        #expect(entry.statusText(at: f.now) == "Requested")
        f.now = time.date
        #expect(entry.statusText(at: f.now) == "Expired request")
        #expect(throws: CoachingIssue.invalidState) { try f.studio("coach").changeStatus(id: id, to: .confirmed) }
    }

    @Test func expiredRequestReleasesRemainderOfWindowForBothParties() throws {
        let f = CoachingFixture(); defer { f.cleanup() }
        let player = f.studio("player")
        let original = try #require(player.starts(for: coachID, minutes: 60).first)
        let id = try player.request(coachID: coachID, start: original, minutes: 60, focus: "Original")
        f.now = original.date
        let next = original.date.addingTimeInterval(900)
        #expect(player.starts(for: "pearl-boost", minutes: 30).contains { $0.date == next })
        let opening = try #require(player.starts(for: coachID, minutes: 30).first { $0.date == next })
        _ = try player.request(coachID: coachID, start: opening, minutes: 30, focus: "Use released time")
        let expired = try #require(f.studio("coach").session(id))
        #expect(expired.status == .expired && expired.updated == original.date)
        #expect(throws: CoachingIssue.invalidState) { try f.studio("coach").changeStatus(expired, to: .confirmed) }
    }

    @Test func staleApprovalCancellationAndMoveCannotChangeAnotherVersion() throws {
        let f = CoachingFixture(); defer { f.cleanup() }
        let player = f.studio("player")
        let choices = player.starts(for: coachID, minutes: 30)
        let first = try #require(choices.first), last = try #require(choices.last)
        let id = try player.request(coachID: coachID, start: first, minutes: 30, focus: "Timing")
        let coach = f.studio("coach")
        let viewed = try #require(coach.session(id))
        try player.reschedule(viewed, to: last, minutes: 30)
        let persisted = try Data(contentsOf: f.file)
        #expect(throws: CoachingIssue.staleRequest) { try coach.changeStatus(viewed, to: .confirmed) }
        #expect(throws: CoachingIssue.staleRequest) { try player.changeStatus(viewed, to: .cancelled) }
        #expect(throws: CoachingIssue.staleRequest) { try player.reschedule(viewed, to: first, minutes: 45) }
        #expect(try Data(contentsOf: f.file) == persisted)
        let latest = try #require(coach.session(id))
        #expect(latest.start == last.date)
        try coach.changeStatus(latest, to: .confirmed)
        #expect(f.studio("player").session(id)?.status == .confirmed)
    }

    @Test func availabilityLabelsIncludeEndDayWhenWindowCrossesMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 23, minute: 45)))
        let end = start.addingTimeInterval(7200)
        var endStyle = Date.FormatStyle.dateTime.hour().minute().weekday(.abbreviated).month(.abbreviated).day()
        endStyle.timeZone = calendar.timeZone
        #expect(CoachingDates.windowLabel(start: start, end: end, calendar: calendar).contains(end.formatted(endStyle)))
    }

    @Test func reservationBucketsCoverDurationAndCrossMidnightBoundary() throws {
        let midnightMinus15 = Date(timeIntervalSince1970: 1_800_056_700)
        let crossMidnight = try CoachingSchedule.reservationBucketEpochs(start: midnightMinus15, minutes: 30)
        let nextDayStart = try CoachingSchedule.reservationBucketEpochs(start: midnightMinus15.addingTimeInterval(900), minutes: 30)
        #expect(crossMidnight.count == 2)
        #expect(!Set(crossMidnight).isDisjoint(with: Set(nextDayStart)))
        #expect(CoachingSchedule.slotLockID(coachUID: "coach-1", bucketEpoch: crossMidnight[1])
            == CoachingSchedule.slotLockID(coachUID: "coach-1", bucketEpoch: nextDayStart[0]))
        #expect(throws: CoachingIssue.invalidTime) {
            _ = try CoachingSchedule.reservationBucketEpochs(start: midnightMinus15.addingTimeInterval(60), minutes: 30)
        }
        #expect(throws: CoachingIssue.invalidTime) {
            _ = try CoachingSchedule.reservationBucketEpochs(start: midnightMinus15, minutes: 15)
        }
    }
}
