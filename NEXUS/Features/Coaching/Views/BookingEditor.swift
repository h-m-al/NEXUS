import Foundation
import SwiftUI

struct BookingEditor: View {
    @Environment(\.dismiss) private var dismiss
    let studio: CoachingStudio
    let listing: CoachingListing
    @State private var original: CoachingBooking?

    @State private var minutes: Int
    @State private var selected: CoachingStart?
    @State private var selectedDay: Date?
    @State private var goal: String
    @State private var confirming = false
    @State private var issue: String?
    @State private var savedID: String?
    @Environment(\.calendar) private var calendar

    init(studio: CoachingStudio, listing: CoachingListing, original: CoachingBooking?) {
        self.studio = studio
        self.listing = listing
        _original = State(initialValue: original)
        _minutes = State(initialValue: original?.minutes ?? 45)
        _goal = State(initialValue: original?.focus ?? "")
    }

    var body: some View {
        let starts = studio.starts(for: listing.id, minutes: minutes, replacing: original?.id)
        let days = Set(starts.map { calendar.startOfDay(for: $0.date) }).sorted()
        let day = selectedDay.flatMap { days.contains($0) ? $0 : nil } ?? days.first
        let times = starts.filter { day == calendar.startOfDay(for: $0.date) }
        let current = selected.flatMap { times.contains($0) ? $0 : nil }
        Group {
            if let id = savedID, let booking = studio.session(id) {
                List {
                    Section {
                        Label(booking.status == .requested ? "Request reserved locally" : "Session confirmed locally",
                              systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(NexusTheme.accent)
                        CoachingSessionRow(session: booking, coachMode: studio.isCoach)
                        LabeledContent("Demo price", value: CoachingListing.amount(booking.priceFils))
                    }
                    Section {
                        NavigationLink("View session details") { CoachingSessionDetail(studio: studio, id: id) }
                        Button("Done") { dismiss() }
                    }
                }
            } else {
                Form {
                    Section(listing.name) {
                        Picker("Duration", selection: $minutes) {
                            ForEach(CoachingBooking.durations, id: \.self) { Text("\($0) min").tag($0) }
                        }.pickerStyle(.segmented)
                        if let price = listing.quote(minutes: minutes) { LabeledContent("Demo price", value: CoachingListing.amount(price)) }
                    }
                    Section {
                        if days.isEmpty {
                            Text("No openings fit this duration. Try a shorter session.").foregroundStyle(.secondary)
                        } else {
                            Picker("Date", selection: Binding(get: { day }, set: { selectedDay = $0; selected = nil })) {
                                ForEach(days, id: \.self) { date in Text(date, format: .dateTime.weekday(.abbreviated).month().day()).tag(Optional(date)) }
                            }
                            Picker("Start time", selection: Binding(get: { current }, set: { selected = $0 })) {
                                Text("Choose time").tag(nil as CoachingStart?)
                                ForEach(times) { opening in
                                    Text("\(opening.date, format: .dateTime.hour().minute()) \(calendar.timeZone.abbreviation(for: opening.date) ?? "")")
                                        .tag(Optional(opening))
                                }
                            }
                        }
                    } header: { Text("Available times") } footer: { Text("Shown in \(TimeZone.current.identifier).") }
                    Section("Training focus") {
                        if original == nil {
                            TextField("What would you like to work on?", text: $goal, axis: .vertical).lineLimit(2...4)
                            Text("\(goal.trimmingCharacters(in: .whitespacesAndNewlines).count) / 160").font(.caption).foregroundStyle(.secondary)
                        } else { Text(goal) }
                    }
                    if original == nil && !times.isEmpty {
                        let focusLength = goal.trimmingCharacters(in: .whitespacesAndNewlines).count
                        if current == nil {
                            Text("Choose a start time to enable Review booking.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else if focusLength == 0 {
                            Text("Enter a training focus (1–160 characters) to continue.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else if focusLength > 160 {
                            Text("Training focus is \(focusLength - 160) character(s) over the 160-character limit.")
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                    Section {
                        Button(original == nil ? "Review booking" : "Review new time") { confirming = true }
                            .disabled(current == nil || !(1...160).contains(goal.trimmingCharacters(in: .whitespacesAndNewlines).count)
                                || original.map { $0.start == current?.date && $0.minutes == minutes } == true)
                    } footer: {
                        Text("The quote is for this local demonstration. No payment is taken.")
                    }
                }
                .confirmationDialog(original == nil ? "Confirm this booking?" : "Move this session?",
                                    isPresented: $confirming, titleVisibility: .visible) {
                    Button("Confirm") { if let current { save(current) } }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    if let current, let price = listing.quote(minutes: minutes) {
                        Text("\(listing.name) · \(current.date.formatted(date: .abbreviated, time: .shortened)) · \(minutes) min · \(CoachingListing.amount(price))")
                    }
                }
            }
        }
        .coachingList()
        .navigationTitle(original == nil ? "Book a session" : "Reschedule")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: minutes) { _, _ in selected = nil }
        .onAppear { studio.reload() }
        .alert("Booking could not be saved", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK", role: .cancel) {
                if let original, studio.session(original.id) != original { dismiss() }
            }
        } message: { Text(issue ?? "") }
    }

    private func save(_ start: CoachingStart) {
        do {
            if let original {
                try studio.reschedule(original, to: start, minutes: minutes)
                savedID = original.id
            } else {
                savedID = try studio.request(coachID: listing.id, start: start, minutes: minutes, focus: goal)
            }
        } catch { issue = error.localizedDescription }
    }
}
