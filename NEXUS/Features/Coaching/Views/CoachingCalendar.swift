import Foundation
import SwiftUI

private enum CoachingRange: String, CaseIterable { case day = "Day", week = "Week", all = "All" }

struct CoachingCalendar: View {
    let studio: CoachingStudio
    @Environment(\.calendar) private var calendar
    @State private var range: CoachingRange = .all
    @State private var day = Date()
    @State private var publishing = false
    @State private var withdrawing: CoachingSlot?
    @State private var issue: String?

    var body: some View {
        let period = interval
        let sessions = studio.sessions.filter { session in
            period.map { CoachingSchedule.overlap(session.start, session.end, $0.start, $0.end) } ?? true
        }
        let slots = studio.isCoach ? studio.windows(for: CoachingListing.studioID).filter { slot in
            period.map { CoachingSchedule.overlap(slot.start, slot.end, $0.start, $0.end) } ?? true
        } : []
        List {
            Section {
                Picker("Schedule range", selection: $range) {
                    ForEach(CoachingRange.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .nexusSelection()
                if range != .all { DatePicker("Show date", selection: $day, displayedComponents: .date) }
            } footer: { Text("Times are shown in \(TimeZone.current.identifier).") }
            Section("Sessions") {
                if sessions.isEmpty {
                    Text("No sessions in this period.").foregroundStyle(NexusTheme.secondary)
                    if range != .all { Button("Show all sessions") { range = .all } }
                }
                ForEach(sessions) { session in
                    NavigationLink { CoachingSessionDetail(studio: studio, id: session.id) } label: {
                        CoachingSessionRow(session: session, coachMode: studio.isCoach)
                    }.accessibilityIdentifier("calendar.session." + session.id)
                }
            }
            if studio.isCoach {
                Section {
                    Button { publishing = true } label: { Label("Publish availability", systemImage: "plus") }
                    if slots.isEmpty {
                        Text("No published openings in this period.").foregroundStyle(NexusTheme.secondary)
                    }
                    ForEach(slots) { slot in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(slot.start, format: .dateTime.weekday(.abbreviated).month().day()).font(.headline)
                            Text(CoachingDates.windowLabel(start: slot.start, end: slot.end, calendar: calendar))
                            if slot.start > studio.now {
                                Button("Withdraw window", role: .destructive) { withdrawing = slot }
                                    .font(.subheadline).buttonStyle(.borderless)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                } header: { Text("Published availability") } footer: {
                    Text("A window containing a reservation must remain published until that reservation is cancelled.")
                }
            }
        }
        .coachingList().navigationTitle(studio.isCoach ? "Your schedule" : "My sessions")
        .onAppear { studio.reload() }
        .studioSheet(isPresented: $publishing) { PublishCoachingWindow(studio: studio) }
        .confirmationDialog("Withdraw this availability?", isPresented: Binding(get: { withdrawing != nil }, set: { if !$0 { withdrawing = nil } }),
                            titleVisibility: .visible, presenting: withdrawing) { slot in
            Button("Withdraw window", role: .destructive) {
                do { try studio.withdraw(slotID: slot.id) } catch { issue = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Could not change availability", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(issue ?? "") }
    }

    private var interval: DateInterval? {
        switch range {
        case .day: return calendar.dateInterval(of: .day, for: day)
        case .week: return calendar.dateInterval(of: .weekOfYear, for: day)
        case .all: return nil
        }
    }
}

private struct PublishCoachingWindow: View {
    let studio: CoachingStudio
    @Environment(\.dismiss) private var dismiss
    @State private var day: Date
    @State private var chosenStart: Date?
    @State private var duration = 60
    @State private var issue: String?
    @Environment(\.calendar) private var calendar

    init(studio: CoachingStudio) {
        self.studio = studio
        _day = State(initialValue: Calendar.current.date(byAdding: .day, value: 1, to: studio.now) ?? studio.now)
    }

    var body: some View {
        let choices = CoachingDates.quarterHours(on: day, after: studio.now, calendar: calendar)
        let evening = choices.first { calendar.component(.hour, from: $0) == 18 }
        let selected = chosenStart.flatMap { choices.contains($0) ? $0 : nil } ?? evening ?? choices.first
        NavigationStack {
            Form {
                DatePicker("Date", selection: $day, in: calendar.startOfDay(for: studio.now)..., displayedComponents: .date)
                if !choices.isEmpty {
                    Picker("Start time", selection: Binding(get: { selected }, set: { chosenStart = $0 })) {
                        ForEach(choices, id: \.self) { date in
                            Text("\(date, format: .dateTime.hour().minute()) \(calendar.timeZone.abbreviation(for: date) ?? "")")
                                .tag(Optional(date))
                        }
                    }
                } else { Text("No more quarter-hour openings today. Choose another date.") }
                Picker("Window length", selection: $duration) {
                    ForEach([30, 60, 90, 120, 180, 240], id: \.self) { Text("\($0) min").tag($0) }
                }
                Section {
                    Button("Publish window") {
                        guard let selected else { return }
                        do { try studio.publish(start: selected, minutes: duration); dismiss() }
                        catch { issue = error.localizedDescription }
                    }.disabled(selected == nil)
                } footer: { Text("The Player demo can book 30-, 45- or 60-minute sessions within these hours.") }
            }
            .nexusReadingColumn(maximum: 600)
            .navigationTitle("Publish availability").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("Could not publish window", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(issue ?? "") }
        }
    }
}
