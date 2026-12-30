import Foundation

nonisolated enum CoachingDates {
    // Walk real instants between local midnights. A short day skips missing times,
    // while a long day offers each repeated wall-clock time with its own offset.
    static func quarterHours(on day: Date, after now: Date, calendar: Calendar) -> [Date] {
        guard let span = calendar.dateInterval(of: .day, for: day) else { return [] }
        let first = ceil(span.start.timeIntervalSince1970 / 900) * 900
        return stride(from: first, to: span.end.timeIntervalSince1970, by: 900)
            .map(Date.init(timeIntervalSince1970:)).filter { $0 > now }
    }

    static func windowLabel(start: Date, end: Date, calendar: Calendar) -> String {
        var time = Date.FormatStyle.dateTime.hour().minute()
        time.timeZone = calendar.timeZone
        let endStyle = calendar.isDate(start, inSameDayAs: end) ? time : time.weekday(.abbreviated).month(.abbreviated).day()
        let startZone = calendar.timeZone.abbreviation(for: start) ?? calendar.timeZone.identifier
        let endZone = calendar.timeZone.abbreviation(for: end) ?? calendar.timeZone.identifier
        return "\(start.formatted(time)) \(startZone) – \(end.formatted(endStyle)) \(endZone)"
    }
}
