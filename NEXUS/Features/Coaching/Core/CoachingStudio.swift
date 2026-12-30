import Foundation
#if SWIFT_PACKAGE
import NexusPlatformCore
#endif
#if canImport(SwiftUI)
import Observation
#endif

nonisolated struct CoachingStart: Identifiable, Hashable {
    let slotID: String
    let date: Date
    var id: Self { self }
}

nonisolated struct CoachSearchResult: Identifiable {
    let listing: CoachingListing
    let match: NexusMatch
    var id: String { listing.id }
}

#if canImport(SwiftUI)
@Observable
#endif
@MainActor
final class CoachingStudio {
    let personaID: String
    private let url: URL?
    private let clock: () -> Date
    private var current = CoachingSchedule(slots: [], bookings: [])
    private(set) var loadError: String?
    private(set) var hasLoaded = false

    init(personaID: String, fileURL: URL? = nil, loadImmediately: Bool = true, clock: @escaping () -> Date = { Date() }) {
        self.personaID = personaID
        self.url = fileURL
        self.clock = clock
        if loadImmediately { reload() }
    }

    var now: Date { clock() }
    var isCoach: Bool { personaID == "coach" }
    var isPlayer: Bool { personaID == "player" }

    private func repository() throws -> NexusJSONStore<CoachingSchedule> {
        let file = try url ?? NexusFiles.url("coaching-v1.json")
        let timestamp = clock()
        return NexusJSONStore(fileURL: file, seed: { CoachingSchedule.sample(now: timestamp) }, validate: CoachingSchedule.validate)
    }

    func reload() {
        do {
            var value = try repository().load()
            value.refresh(now: now)
            current = value
            hasLoaded = true
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func update(_ action: (inout CoachingSchedule, Date) throws -> Void) throws {
        let store = try repository()
        let instant = clock()
        var next: CoachingSchedule
        do {
            next = try store.load()
        } catch {
            loadError = error.localizedDescription
            throw error
        }
        next.refresh(now: instant)
        current = next
        loadError = nil
        try action(&next, instant)
        try store.save(next)
        current = next
    }

    func search(_ query: String, game: String?, preferences: NexusPreferences, approved: [String: String]) -> [CoachSearchResult] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return CoachingListing.directory(approvedCoaches: approved).filter { listing in
            (game == nil || listing.game.caseInsensitiveCompare(game ?? "") == .orderedSame)
                && (term.isEmpty || [listing.name, listing.game, listing.specialty].contains { $0.localizedCaseInsensitiveContains(term) })
        }.map { listing in
            CoachSearchResult(listing: listing, match: preferences.match(game: listing.game, language: listing.language, rank: listing.rank, style: listing.style))
        }.sorted {
            if $0.match.score != $1.match.score { return $0.match.score > $1.match.score }
            return $0.listing.id < $1.listing.id
        }
    }

    var sessions: [CoachingBooking] {
        current.bookings.filter { isCoach ? $0.coachID == CoachingListing.studioID : isPlayer && $0.playerID == personaID }
            .sorted { $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start }
    }

    func session(_ id: String) -> CoachingBooking? { sessions.first { $0.id == id } }

    func windows(for coach: String) -> [CoachingSlot] {
        current.slots.filter { $0.coachID == coach && !$0.withdrawn && $0.end > now }.sorted { $0.start < $1.start }
    }

    func starts(for coach: String, minutes: Int, replacing bookingID: String? = nil) -> [CoachingStart] {
        guard CoachingBooking.durations.contains(minutes) else { return [] }
        let player = bookingID.flatMap { session($0)?.playerID } ?? personaID
        let instant = now
        let conflicts = current.bookings.filter { booking in
            booking.id != bookingID && booking.occupiesTime(at: instant) && booking.end > instant
                && (booking.coachID == coach || booking.playerID == player)
        }
        return windows(for: coach).flatMap { slot -> [CoachingStart] in
            let occupied = conflicts.filter { CoachingSchedule.overlap(slot.start, slot.end, $0.start, $0.end) }
            var choices: [CoachingStart] = []
            var start = slot.start
            while start.addingTimeInterval(Double(minutes) * 60) <= slot.end {
                let end = start.addingTimeInterval(Double(minutes) * 60)
                if start > instant && !occupied.contains(where: { CoachingSchedule.overlap(start, end, $0.start, $0.end) }) {
                    choices.append(CoachingStart(slotID: slot.id, date: start))
                }
                start.addTimeInterval(900)
            }
            return choices
        }
    }

    @discardableResult
    func request(coachID: String, start: CoachingStart, minutes: Int, focus: String) throws -> String {
        guard isPlayer else { throw CoachingIssue.permission }
        let goal = focus.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...160).contains(goal.count) else { throw CoachingIssue.invalidFocus }
        let id = UUID().uuidString
        try update { schedule, instant in
            let coach = try Self.checkOpening(start, coachID: coachID, playerID: personaID, minutes: minutes,
                                              schedule: schedule, now: instant, replacing: nil)
            guard let price = coach.quote(minutes: minutes) else { throw CoachingIssue.invalidTime }
            schedule.bookings.append(CoachingBooking(id: id, coachID: coachID, playerID: personaID, slotID: start.slotID,
                start: start.date, minutes: minutes, priceFils: price, focus: goal, created: instant, updated: instant,
                status: coach.automaticConfirmation ? .confirmed : .requested))
        }
        return id
    }

    private static func checkOpening(_ start: CoachingStart, coachID: String, playerID: String, minutes: Int,
                                     schedule: CoachingSchedule, now: Date, replacing: String?) throws -> CoachingListing {
        guard let coach = CoachingListing.fixtures.first(where: { $0.id == coachID }),
              let slot = schedule.slots.first(where: { $0.id == start.slotID && $0.coachID == coachID && !$0.withdrawn }) else {
            throw CoachingIssue.unavailable
        }
        guard CoachingBooking.durations.contains(minutes), CoachingSchedule.onQuarterHour(start.date), start.date > now,
              slot.start <= start.date, start.date.addingTimeInterval(Double(minutes) * 60) <= slot.end else { throw CoachingIssue.invalidTime }
        guard schedule.isFree(coachID: coachID, playerID: playerID, start: start.date, minutes: minutes, replacing: replacing) else {
            throw CoachingIssue.bookingConflict
        }
        return coach
    }

    func changeStatus(_ expected: CoachingBooking, to status: CoachingStatus, reason: String = "") throws {
        try update { schedule, instant in
            guard let index = schedule.bookings.firstIndex(where: { $0.id == expected.id }) else { throw CoachingIssue.unavailable }
            let entry = schedule.bookings[index]
            let managing = isCoach && entry.coachID == CoachingListing.studioID
            let owner = isPlayer && entry.playerID == personaID
            guard managing || owner else { throw CoachingIssue.permission }
            guard entry == expected else { throw CoachingIssue.staleRequest }
            guard instant >= entry.updated else { throw CoachingIssue.invalidTime }
            switch status {
            case .requested, .expired: throw CoachingIssue.invalidState
            case .declined:
                guard managing else { throw CoachingIssue.permission }
                guard entry.status == .requested, entry.start > instant, entry.proposal == nil else { throw CoachingIssue.invalidState }
                let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
                guard CoachingProposal.valid(text) else { throw CoachingIssue.invalidReason }
                schedule.bookings[index].declineReason = text
            case .confirmed:
                guard managing else { throw CoachingIssue.permission }
                guard entry.status == .requested && entry.start > instant && entry.proposal == nil else { throw CoachingIssue.invalidState }
            case .completed:
                guard managing else { throw CoachingIssue.permission }
                guard entry.status == .confirmed && entry.end <= instant else { throw CoachingIssue.invalidState }
            case .cancelled:
                guard owner || (managing && entry.status == .confirmed) else { throw CoachingIssue.permission }
                guard entry.status == .requested || entry.status == .confirmed, entry.start > instant else { throw CoachingIssue.invalidState }
            }
            schedule.bookings[index].proposal = nil
            schedule.bookings[index].status = status
            schedule.bookings[index].updated = instant
        }
    }

    func assignPracticePlan(_ plan: PracticePlan?, to expected: CoachingBooking) throws {
        try update { schedule, instant in
            guard let index = schedule.bookings.firstIndex(where: { $0.id == expected.id }) else {
                throw CoachingIssue.unavailable
            }
            let entry = schedule.bookings[index]
            guard isCoach && entry.coachID == CoachingListing.studioID else {
                throw CoachingIssue.permission
            }
            guard entry == expected else { throw CoachingIssue.staleRequest }
            guard entry.status == .confirmed else { throw CoachingIssue.invalidState }
            guard instant >= entry.updated else { throw CoachingIssue.invalidTime }

            let snapshot: PracticePlan?
            if let plan {
                let normalized = try plan.normalized()
                guard UUID(uuidString: normalized.id)?.uuidString == normalized.id else {
                    throw PracticeIssue.changed
                }
                snapshot = normalized
            } else {
                snapshot = nil
            }

            schedule.bookings[index].practicePlan = snapshot
            schedule.bookings[index].updated = instant
        }
    }

    func propose(_ expected: CoachingBooking, to start: CoachingStart, minutes: Int, reason: String) throws {
        let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isCoach, expected.coachID == CoachingListing.studioID else { throw CoachingIssue.permission }
        guard CoachingProposal.valid(text) else { throw CoachingIssue.invalidReason }
        try update { schedule, instant in
            guard let i = schedule.bookings.firstIndex(where: { $0.id == expected.id }), schedule.bookings[i] == expected
            else { throw CoachingIssue.staleRequest }
            guard [.requested, .confirmed].contains(expected.status), expected.proposal == nil,
                  expected.start > instant, instant >= expected.updated,
                  start.date != expected.start || minutes != expected.minutes else { throw CoachingIssue.invalidState }
            _ = try Self.checkOpening(start, coachID: expected.coachID, playerID: expected.playerID, minutes: minutes,
                                      schedule: schedule, now: instant, replacing: expected.id)
            schedule.bookings[i].proposal = CoachingProposal(slotID: start.slotID, start: start.date, minutes: minutes, reason: text)
            schedule.bookings[i].updated = instant
        }
    }

    func closeProposal(_ expected: CoachingBooking) throws {
        try update { schedule, instant in
            guard let i = schedule.bookings.firstIndex(where: { $0.id == expected.id }), schedule.bookings[i] == expected
            else { throw CoachingIssue.staleRequest }
            guard (isPlayer && expected.playerID == personaID) || (isCoach && expected.coachID == CoachingListing.studioID)
            else { throw CoachingIssue.permission }
            guard expected.proposal != nil, instant >= expected.updated else { throw CoachingIssue.invalidState }
            schedule.bookings[i].proposal = nil
            schedule.bookings[i].updated = instant
        }
    }

    func reschedule(_ expected: CoachingBooking, to start: CoachingStart, minutes: Int) throws {
        try update { schedule, instant in
            guard let i = schedule.bookings.firstIndex(where: { $0.id == expected.id }) else { throw CoachingIssue.unavailable }
            let old = schedule.bookings[i]
            guard isPlayer, old.playerID == personaID else {
                throw CoachingIssue.permission
            }
            guard old == expected else { throw CoachingIssue.staleRequest }
            if let proposal = old.proposal {
                guard proposal.slotID == start.slotID && proposal.start == start.date && proposal.minutes == minutes
                else { throw CoachingIssue.invalidState }
            }
            guard (old.status == .requested || old.status == .confirmed), old.start > instant, instant >= old.updated,
                  old.start != start.date || old.minutes != minutes else { throw CoachingIssue.invalidState }
            let coach = try Self.checkOpening(start, coachID: old.coachID, playerID: old.playerID, minutes: minutes,
                                              schedule: schedule, now: instant, replacing: expected.id)
            guard let price = coach.quote(minutes: minutes) else { throw CoachingIssue.invalidTime }
            schedule.bookings[i].slotID = start.slotID
            schedule.bookings[i].start = start.date
            schedule.bookings[i].minutes = minutes
            schedule.bookings[i].priceFils = price
            schedule.bookings[i].updated = instant
            schedule.bookings[i].status = old.proposal != nil || coach.automaticConfirmation ? .confirmed : .requested
            schedule.bookings[i].proposal = nil
        }
    }

    func publish(start: Date, minutes: Int) throws {
        guard isCoach else { throw CoachingIssue.permission }
        try update { schedule, instant in
            guard CoachingSchedule.onQuarterHour(start), start > instant, [30, 60, 90, 120, 180, 240].contains(minutes) else {
                throw CoachingIssue.invalidTime
            }
            let end = start.addingTimeInterval(Double(minutes) * 60)
            guard !schedule.slots.contains(where: {
                $0.coachID == CoachingListing.studioID && !$0.withdrawn && CoachingSchedule.overlap(start, end, $0.start, $0.end)
            }) else { throw CoachingIssue.slotConflict }
            schedule.slots.append(CoachingSlot(id: UUID().uuidString, coachID: CoachingListing.studioID, start: start, end: end))
        }
    }

    func withdraw(slotID: String) throws {
        guard isCoach else { throw CoachingIssue.permission }
        try update { schedule, instant in
            guard let i = schedule.slots.firstIndex(where: { $0.id == slotID && $0.coachID == CoachingListing.studioID && !$0.withdrawn }),
                  schedule.slots[i].start > instant else { throw CoachingIssue.unavailable }
            guard !schedule.bookings.contains(where: { $0.slotID == slotID && $0.occupiesTime }) else { throw CoachingIssue.bookingConflict }
            schedule.slots[i].withdrawn = true
        }
    }
}
