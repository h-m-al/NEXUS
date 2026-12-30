import Foundation

nonisolated struct CoachingSchedule: Codable, Equatable {
    var version = 1
    var slots: [CoachingSlot]
    var bookings: [CoachingBooking]

    static func sample(now: Date) -> Self {
        let day = floor(now.timeIntervalSince1970 / 86_400) * 86_400
        // Templates use an absolute UTC anchor; all screens format dates in the device time zone.
        let past = Date(timeIntervalSince1970: day - 86_400 + 14 * 3600)
        let practice = CoachingSlot(id: "studio-practice", coachID: CoachingListing.studioID,
                                   start: past, end: past.addingTimeInterval(3600))
        let lesson = CoachingBooking(id: "practice-review", coachID: practice.coachID, playerID: "practice-player",
                                     slotID: practice.id, start: past, minutes: 45, priceFils: 6_000,
                                     focus: "Practice fixture · review a two-player retake.",
                                     created: past.addingTimeInterval(-7200), updated: past.addingTimeInterval(-3600), status: .confirmed)
        var seed = Self(slots: [practice], bookings: [lesson])
        for offset in [1, 2, 4, 7] {
            let start = Date(timeIntervalSince1970: day + Double(offset) * 86_400 + 15 * 3600)
            seed.slots.append(CoachingSlot(id: "studio-initial-\(offset)", coachID: CoachingListing.studioID,
                                           start: start, end: start.addingTimeInterval(7200)))
        }
        seed.refreshInstantSlots(now: now)
        return seed
    }

    mutating func refresh(now: Date) {
        for index in bookings.indices where bookings[index].status == .requested && bookings[index].start <= now {
            bookings[index].proposal = nil
            bookings[index].status = .expired
            bookings[index].updated = bookings[index].start
        }
        refreshInstantSlots(now: now)
    }

    private mutating func refreshInstantSlots(now: Date) {
        let referenced = Set(bookings.map(\.slotID))
        slots.removeAll { $0.coachID != CoachingListing.studioID && $0.end <= now && !referenced.contains($0.id) }
        var ids = Set(slots.map(\.id))
        let day = Int(floor(now.timeIntervalSince1970 / 86_400))
        for coach in CoachingListing.fixtures where coach.automaticConfirmation {
            for offset in 1...7 {
                let date = day + offset
                let id = "\(coach.id)/\(date)"
                guard ids.insert(id).inserted else { continue }
                let start = Date(timeIntervalSince1970: Double(date) * 86_400 + 15 * 3600)
                slots.append(CoachingSlot(id: id, coachID: coach.id, start: start, end: start.addingTimeInterval(7200)))
            }
        }
    }

    static func onQuarterHour(_ value: Date) -> Bool {
        let seconds = value.timeIntervalSince1970
        return seconds.isFinite && abs(seconds) < 32_000_000_000 && seconds.truncatingRemainder(dividingBy: 900) == 0
    }

    static func overlap(_ aStart: Date, _ aEnd: Date, _ bStart: Date, _ bEnd: Date) -> Bool {
        aStart < bEnd && bStart < aEnd
    }

    static func validate(_ value: Self) throws {
        let listings = Dictionary(uniqueKeysWithValues: CoachingListing.fixtures.map { ($0.id, $0) })
        guard value.version == 1, Set(value.slots.map(\.id)).count == value.slots.count,
              Set(value.bookings.map(\.id)).count == value.bookings.count else { throw CoachingIssue.invalidArchive }
        let slots = Dictionary(uniqueKeysWithValues: value.slots.map { ($0.id, $0) })
        var latestSlotEnd: [String: Date] = [:]
        for slot in value.slots.sorted(by: { $0.start < $1.start }) {
            let length = slot.end.timeIntervalSince(slot.start)
            guard !slot.id.isEmpty, listings[slot.coachID] != nil, onQuarterHour(slot.start), onQuarterHour(slot.end),
                  (1800...14_400).contains(length),
                  slot.withdrawn || (latestSlotEnd[slot.coachID].map({ $0 <= slot.start }) ?? true) else { throw CoachingIssue.invalidArchive }
            if !slot.withdrawn { latestSlotEnd[slot.coachID] = slot.end }
        }
        var coachEnds: [String: Date] = [:]
        var playerEnds: [String: Date] = [:]
        for booking in value.bookings.sorted(by: { $0.start < $1.start }) {
            guard let slot = slots[booking.slotID], let coach = listings[booking.coachID],
                  !booking.id.isEmpty, ["player", "practice-player"].contains(booking.playerID),
                  coach.id == slot.coachID, onQuarterHour(booking.start), CoachingBooking.durations.contains(booking.minutes),
                  booking.priceFils == coach.quote(minutes: booking.minutes),
                  (1...160).contains(booking.focus.count), booking.focus == booking.focus.trimmingCharacters(in: .whitespacesAndNewlines),
                  booking.start >= slot.start, booking.end <= slot.end,
                  booking.created.timeIntervalSince1970.isFinite, booking.updated.timeIntervalSince1970.isFinite,
                  (!slot.withdrawn || !booking.occupiesTime || booking.status == .completed),
                  booking.created <= booking.start, booking.updated >= booking.created,
                  booking.status != .completed || booking.updated >= booking.end,
                  booking.status != .expired || booking.updated == booking.start,
                  booking.status != .requested || booking.updated < booking.start
            else { throw CoachingIssue.invalidArchive }
            guard (booking.status == .declined) == (booking.declineReason != nil),
                  booking.declineReason.map(CoachingProposal.readable) ?? true else { throw CoachingIssue.invalidArchive }
            if let offer = booking.proposal {
                guard booking.status == .requested || booking.status == .confirmed,
                      booking.coachID == CoachingListing.studioID, CoachingProposal.readable(offer.reason),
                      let target = slots[offer.slotID], target.coachID == booking.coachID,
                      CoachingBooking.durations.contains(offer.minutes), onQuarterHour(offer.start),
                      offer.start >= target.start, offer.end <= target.end,
                      offer.start != booking.start || offer.minutes != booking.minutes else { throw CoachingIssue.invalidArchive }
            }
            if let plan = booking.practicePlan {
                guard UUID(uuidString: plan.id)?.uuidString == plan.id,
                      (try? plan.normalized()) == plan else {
                    throw CoachingIssue.invalidArchive
                }
            }
            if booking.occupiesTime {
                guard coachEnds[booking.coachID].map({ $0 <= booking.start }) ?? true,
                      playerEnds[booking.playerID].map({ $0 <= booking.start }) ?? true else { throw CoachingIssue.invalidArchive }
                coachEnds[booking.coachID] = booking.end
                playerEnds[booking.playerID] = booking.end
            }
        }
    }

    func isFree(coachID: String, playerID: String, start: Date, minutes: Int, replacing: String? = nil) -> Bool {
        let end = start.addingTimeInterval(Double(minutes) * 60)
        return !bookings.contains { other in
            other.id != replacing && other.occupiesTime && (other.coachID == coachID || other.playerID == playerID)
                && Self.overlap(start, end, other.start, other.end)
        }
    }

    static func reservationBucketEpochs(start: Date, minutes: Int) throws -> [Int] {
        guard onQuarterHour(start), CoachingBooking.durations.contains(minutes) else {
            throw CoachingIssue.invalidTime
        }
        let base = Int(start.timeIntervalSince1970)
        return (0..<(minutes / 15)).map { base + $0 * 900 }
    }

    static func slotLockID(coachUID: String, bucketEpoch: Int) -> String {
        "\(coachUID)__\(bucketEpoch)"
    }
}
