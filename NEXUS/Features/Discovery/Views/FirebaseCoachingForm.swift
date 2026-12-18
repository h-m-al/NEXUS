import SwiftUI

@MainActor
struct FirebaseCoachingForm: View {
    let model: FirebaseWorkspaceModel
    let account: ExternalIdentity

    private enum Page: String, CaseIterable {
        case browse = "Browse coaches", mine = "My sessions", desk = "Coach dashboard"
    }
    @State private var page = Page.browse
    @State private var coaches: [FirebaseBookingService.Coach] = []
    @State private var coach: FirebaseBookingService.Coach?
    @State private var openings: [FirebaseBookingService.Opening] = []
    @State private var draft = FirebaseBookingService.Draft()
    @State private var availabilityNotice: String?
    @State private var sessions: [ConnectedBooking] = []
    @State private var search = ""
    @State private var preferences = SquadPreferences()
    @State private var confirming = false
    @State private var publishDate = Date.now.addingTimeInterval(86400)
    @State private var minutes = 45
    @State private var cancelBooking: ConnectedBooking?
    @State private var detailBooking: ConnectedBooking?
    @State private var moving: ConnectedBooking?
    @State private var loaded = false
    @Environment(\.calendar) private var calendar
    @State private var period = Period.all
    @State private var displayDate = Date.now
    private enum Period: String, CaseIterable { case day = "Day", week = "Week", all = "All" }

    init(model: FirebaseWorkspaceModel, account: ExternalIdentity) {
        self.model = model
        self.account = account
        _page = State(initialValue: account.isCoach ? .desk : .browse)
    }

    private var interval: DateInterval? {
        switch period {
        case .all: return nil
        case .day: return calendar.dateInterval(of: .day, for: displayDate)
        case .week: return calendar.dateInterval(of: .weekOfYear, for: displayDate)
        }
    }

    var body: some View {
        Section {
            Picker("Coaching", selection: $page) {
                ForEach(Page.allCases.filter { $0 != .desk || account.isCoach }, id: \.self) {
                    Text($0.rawValue).tag($0)
                }
            }
            Button("Refresh", systemImage: "arrow.clockwise") { refresh() }
        }
        .sheet(item: $detailBooking) { booking in
            ConnectedPracticeSessionDetails(model: model, bookingID: booking.id)
        }
        .sheet(item: $moving, onDismiss: { refresh() }) { booking in
            RescheduleSessionForm(service: model.bookings, booking: booking) { saved in
                if let index = sessions.firstIndex(where: { $0.id == saved.id }) { sessions[index] = saved }
                moving = nil
            }
        }
        .onAppear { refresh() }
        .onChange(of: page) { _, _ in
            loaded = false; sessions = []; openings = []; coach = nil; resetRequest(); refresh()
        }

        if page == .browse {
            browser
        } else {
            if page == .desk { availability }
            if page == .desk && loaded {
                Section("Achievements") {
                    let durations = ConnectedBooking.completedMinutes(for: account.userID, sessions: sessions)
                    ForEach(CoachingMilestone.progress(completedMinutes: durations)) { badge in
                        LabeledContent {
                            Text(badge.earned ? "Earned" : "\(badge.current) / \(badge.goal)")
                        } label: { Label(badge.title, systemImage: badge.symbol) }
                        .accessibilityHint(badge.detail)
                    }
                }
            }
            Section("Calendar") {
                Picker("Show sessions", selection: $period) {
                    ForEach(Period.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                if period != .all { DatePicker("Date", selection: $displayDate, displayedComponents: .date) }
                Text("Times in " + calendar.timeZone.identifier).font(.footnote).foregroundStyle(.secondary)
            }
            Section(page == .desk ? "Booking requests and sessions" : "My sessions") {
                let visible = sessions.filter { $0.overlaps(interval) }
                if loaded && visible.isEmpty { Text("No sessions in this period.").foregroundStyle(.secondary) }
                ForEach(visible) { booking in sessionRow(booking) }
            }
            .confirmationDialog("Cancel this session?", isPresented: Binding(
                get: { cancelBooking != nil }, set: { if !$0 { cancelBooking = nil } }),
                presenting: cancelBooking) { booking in
                    Button("Cancel session", role: .destructive) { change(booking, .cancel) }
                } message: { _ in Text("The opening will be available to book again.") }
        }
    }

    @ViewBuilder private var browser: some View {
        if let coach {
            Section(coach.name) {
                Label(coach.game, systemImage: "gamecontroller")
                Button("Back to coaches") {
                    self.coach = nil; openings = []; resetRequest(); refresh()
                }
            }
            Section("Choose an opening") {
                if let availabilityNotice { Text(availabilityNotice).foregroundStyle(NexusTheme.secondary) }
                if loaded && openings.isEmpty { Text("No upcoming openings.").foregroundStyle(.secondary) }
                ForEach(openings) { item in
                    Button {
                        draft.opening = item; availabilityNotice = nil
                    } label: {
                        Label(slotLabel(item), systemImage: draft.opening == item ? "checkmark.circle.fill" : "circle")
                    }
                }
            }
            if let opening = draft.opening {
                Section("Training focus") {
                    TextField("What would you like to practise?", text: $draft.focus, axis: .vertical)
                    Button("Confirm booking") { confirming = true }
                        .disabled(draft.focus.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.focus.unicodeScalars.count > 160)
                }
                .confirmationDialog("Confirm booking", isPresented: $confirming, titleVisibility: .visible) {
                    Button("Send booking request") {
                        model.perform {
                            do {
                                _ = try await model.bookings.reserve(requestID: draft.requestID, coachUID: coach.id,
                                    slotID: opening.id, start: opening.start, minutes: opening.minutes, focus: draft.focus)
                            } catch BookingServiceIssue.slotUnavailable {
                                draft.opening = nil
                                openings = []
                                loaded = false
                                availabilityNotice = "That time is no longer available. Your training focus is saved."
                                openings = try await model.bookings.openings(coach: coach.id)
                                loaded = true
                                return nil
                            }
                            resetRequest(); self.coach = nil; page = .mine
                            return "Booking requested. Your coach can now confirm it."
                        }
                    }
                } message: { Text("\(coach.name) · \(slotLabel(opening))\n\(draft.focus)") }
            }
        } else {
            Section("Coach marketplace") {
                TextField("Search coach or game", text: $search)
                let visible = preferences.coaches(coaches, viewer: account.userID, search: search)
                if loaded && visible.isEmpty { Text("No matching coaches.").foregroundStyle(.secondary) }
                ForEach(visible) { item in
                    Button {
                        coach = item; loaded = false; openings = []; resetRequest(); refresh()
                    } label: {
                        VStack(alignment: .leading) {
                            Label(item.name, systemImage: "checkmark.seal")
                            Text(item.game).font(.subheadline).foregroundStyle(.secondary)
                            ForEach(preferences.matching.match(game: item.game).reasons, id: \.self) { reason in
                                Text(reason).font(.caption).foregroundStyle(NexusTheme.accent)
                            }
                        }
                    }
                }
            }
        }
    }

    private var availability: some View {
        Section("Availability") {
            DatePicker("Start time", selection: $publishDate, in: Date.now...)
            Picker("Duration", selection: $minutes) {
                ForEach([30, 45, 60], id: \.self) { Text("\($0) minutes").tag($0) }
            }
            let start = Date(timeIntervalSince1970: ceil(publishDate.timeIntervalSince1970 / 900) * 900)
            Text("Time zone: " + TimeZone.current.identifier).font(.footnote).foregroundStyle(.secondary)
            Button("Publish \(start.formatted(date: .abbreviated, time: .shortened))") {
                model.perform {
                    try await model.bookings.publish(start: start, minutes: minutes)
                    openings = try await model.bookings.openings(coach: account.userID)
                    return "Opening published."
                }
            }
            ForEach(openings) { item in
                HStack {
                    Text(slotLabel(item))
                    Spacer()
                    Button("Withdraw") {
                        model.perform {
                            try await model.bookings.withdraw(opening: item)
                            openings.removeAll { $0.id == item.id }
                            return "Opening withdrawn."
                        }
                    }
                }
            }
        }
    }

    private func sessionRow(_ booking: ConnectedBooking) -> some View {
        let date = Date(timeIntervalSince1970: Double(booking.startEpoch))
        let other = page == .desk ? booking.playerUID : booking.coachUID
        return VStack(alignment: .leading, spacing: 6) {
            Text(booking.focus).font(.headline)
            Text(date, format: .dateTime.weekday(.abbreviated).month().day())
            Text(CoachingDates.windowLabel(start: date, end: booking.end, calendar: calendar))
            Text(page == .desk ? "Player " + other : "Coach " + (coaches.first { $0.id == other }?.name ?? other))
                .font(.footnote).foregroundStyle(.secondary)
            let status = booking.status == "requested" ? (date <= .now ? "Request expired" : "Pending coach confirmation") : booking.status.capitalized
            Text(status).font(.subheadline.weight(.semibold)).accessibilityLabel("Status: " + status)
            Button("Session details") { detailBooking = booking }.buttonStyle(.bordered)
            if booking.previousStart != nil {
                Button("Finish releasing previous time") {
                    model.perform {
                        let saved = try await model.bookings.finishReschedule(booking)
                        if let index = sessions.firstIndex(where: { $0.id == saved.id }) { sessions[index] = saved }
                        return "Previous time released."
                    }
                }.buttonStyle(.bordered)
            }
            if booking.previousStart == nil && page == .desk && booking.status == "requested" && date > .now {
                Button("Accept request") { change(booking, .confirm) }.buttonStyle(.borderedProminent)
            }
            if booking.previousStart == nil && page == .desk && booking.status == "confirmed" && date.addingTimeInterval(Double(booking.minutes * 60)) <= .now {
                Button("Mark completed") { change(booking, .complete) }.buttonStyle(.bordered)
            }
            if booking.previousStart == nil && ["requested", "confirmed"].contains(booking.status) && date > .now {
                Button("Reschedule") { moving = booking }.buttonStyle(.bordered)
                Button("Cancel session", role: .destructive) { cancelBooking = booking }.buttonStyle(.bordered)
            }
        }.padding(.vertical, 4)
    }

    private func slotLabel(_ item: FirebaseBookingService.Opening) -> String {
        "\(item.start.formatted(date: .abbreviated, time: .shortened)) · \(item.minutes) minutes"
    }

    private func resetRequest() {
        draft = FirebaseBookingService.Draft(); confirming = false; availabilityNotice = nil
    }

    private func change(_ booking: ConnectedBooking, _ action: FirebaseBookingService.Action) {
        model.perform {
            let saved = try await model.bookings.change(booking, to: action)
            if let index = sessions.firstIndex(where: { $0.id == saved.id }) { sessions[index] = saved }
            if action == .cancel && page == .desk { openings = try await model.bookings.openings(coach: account.userID) }
            return "Session \(saved.status)."
        }
    }

    private func refresh() {
        model.perform {
            if page == .browse, let coach {
                openings = try await model.bookings.openings(coach: coach.id)
                let previous = draft.opening
                draft.refresh(from: openings)
                if previous != nil && draft.opening == nil {
                    availabilityNotice = "That time is no longer available. Your training focus is saved."
                }
            } else {
                if page == .browse { preferences = try await FirebasePrivatePreferences(account: model.account).load().squad }
                coaches = try await model.bookings.coaches()
                if page != .browse { sessions = try await model.bookings.sessions(asCoach: page == .desk) }
                if page == .desk { openings = try await model.bookings.openings(coach: account.userID) }
            }
            loaded = true
            return nil
        }
    }
}

@MainActor
private struct RescheduleSessionForm: View {
    let service: FirebaseBookingService
    let booking: ConnectedBooking
    let changed: (ConnectedBooking) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar
    @State private var openings: [FirebaseBookingService.Opening] = []
    @State private var selection: FirebaseBookingService.Opening?
    @State private var busy = false
    @State private var loaded = false
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Current session") {
                    Text(booking.focus).font(.headline)
                    Text(booking.start, format: .dateTime.weekday().month().day())
                    Text(CoachingDates.windowLabel(start: booking.start, end: booking.end, calendar: calendar))
                }
                Section("Choose a new time") {
                    if busy { ProgressView() }
                    if loaded && openings.isEmpty { Text("No other openings available.").foregroundStyle(.secondary) }
                    ForEach(openings) { item in
                        Button { selection = item } label: {
                            VStack(alignment: .leading) {
                                Label(item.start.formatted(date: .abbreviated, time: .omitted),
                                      systemImage: item == selection ? "checkmark.circle.fill" : "circle")
                                Text(CoachingDates.windowLabel(start: item.start, end: item.start.addingTimeInterval(Double(item.minutes * 60)),
                                                              calendar: calendar)).font(.subheadline)
                            }
                        }
                    }
                    Button("Refresh openings") { Task { await load() } }
                }
                if let notice { Text(notice).foregroundStyle(NexusTheme.danger) }
                if let selection {
                    Section {
                        Button("Move session") { Task { await save(selection) } }.buttonStyle(.borderedProminent)
                    } footer: {
                        Text(service.account.identity?.userID == booking.playerUID
                             ? "Your coach will review the new time. Your training focus and drills stay with this session."
                             : "The new time will be confirmed on both calendars.")
                    }
                }
            }
            .disabled(busy)
            .navigationTitle("Reschedule session").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(busy) } }
            .interactiveDismissDisabled(busy)
            .task { await load() }
        }
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            openings = try await service.openings(coach: booking.coachUID, replacing: booking)
            if let selection, !openings.contains(selection) { self.selection = nil }
            loaded = true
        } catch { notice = error.localizedDescription }
    }

    private func save(_ choice: FirebaseBookingService.Opening) async {
        guard !busy else { return }
        busy = true
        do {
            let saved = try await service.reschedule(booking, to: choice)
            changed(saved)
            dismiss()
        } catch {
            notice = error.localizedDescription
            busy = false
            await load()
        }
        busy = false
    }
}
