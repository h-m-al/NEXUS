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
    @State private var confirmationCount = 0
    @State private var syncGeneration = UUID()
    @State private var syncIssue: String?
    @State private var sessionNotice: String?
    @State private var receipt: BookingReservationOutcome?
    @State private var scope = ConnectedBooking.Scope.all
    @State private var now = Date.now
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @State private var preferences = SquadPreferences()
    @State private var confirming = false
    @State private var publishDate = Date.now.addingTimeInterval(86400)
    @State private var minutes = 45
    @State private var cancelBooking: ConnectedBooking?
    @State private var declineBooking: ConnectedBooking?
    @State private var editingOpening: FirebaseBookingService.Opening?
    @State private var detailBooking: ConnectedBooking?
    @State private var moving: ConnectedBooking?
    @State private var editingOffer: FirebaseBookingService.Coach?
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
        .sensoryFeedback(.success, trigger: confirmationCount)
        .sheet(item: $detailBooking, onDismiss: { refresh() }) { booking in
            ConnectedPracticeSessionDetails(model: model, bookingID: booking.id)
        }
        .sheet(item: $moving, onDismiss: { refresh() }) { booking in
            RescheduleSessionForm(service: model.bookings, booking: booking) { saved in
                if let index = sessions.firstIndex(where: { $0.id == saved.id }) { sessions[index] = saved }
                period = .all
                scope = .all
                sessionNotice = saved.status == "requested" ? "New time requested. Your coach will review it." : "Session moved on both calendars."
                moving = nil
            }
        }
        .sheet(item: $editingOffer, onDismiss: { refresh() }) { listing in
            CoachingOfferEditor(service: model.bookings, original: listing)
        }
        .confirmationDialog("Decline this request?", isPresented: Binding(
            get: { declineBooking != nil }, set: { if !$0 { declineBooking = nil } }),
            presenting: declineBooking) { booking in
                Button("Decline request", role: .destructive) { change(booking, .decline) }
            } message: { _ in Text("The player will see your decision and the time will be available again.") }
        .onAppear { refresh() }
        .onChange(of: page) { _, _ in
            sessions = []; openings = []; coach = nil; editingOpening = nil
            period = .all; scope = .all; syncIssue = nil; sessionNotice = nil
            if page == .mine, let receipt {
                sessions = [receipt.booking]
                sessionNotice = receipt.replayed ? "Your existing session is shown below." : "Request sent to your coach."
            }
            receipt = nil
            loaded = false; resetRequest(); refresh()
        }

        if page == .browse {
            browser
        } else {
            if page == .desk && loaded {
                Section("Studio overview") {
                    let pending = sessions.filter { $0.status == "requested" && $0.start > .now }
                    let coming = sessions.filter { $0.status == "confirmed" && $0.end > .now }
                    LabeledContent("Requests awaiting confirmation", value: String(pending.count))
                    LabeledContent("Upcoming confirmed sessions", value: String(coming.count))
                    let earned = sessions.filter { $0.status == "completed" }.compactMap(\.priceFils)
                    if !earned.isEmpty {
                        LabeledContent("Completed session value", value: CoachingListing.amount(earned.reduce(0, +)))
                            .accessibilityHint("Total agreed price of completed sessions.")
                    }
                    if let listing = coaches.first(where: { $0.id == account.userID }) {
                        Button(listing.headline == nil ? "Publish coaching offer" : "Edit coaching offer") { editingOffer = listing }
                    }
                }
                Section("Achievements") {
                    let durations = ConnectedBooking.completedMinutes(for: account.userID, sessions: sessions)
                    let positiveReviews = sessions.filter { $0.status == "completed" && ($0.rating ?? 0) >= 4 }.count
                    ForEach(CoachingMilestone.progress(completedMinutes: durations) + [CoachingMilestone.recommendation(positiveReviews: positiveReviews)]) { badge in
                        LabeledContent {
                            Text(badge.earned ? "Earned" : "\(badge.current) / \(badge.goal)")
                        } label: { Label(badge.title, systemImage: badge.symbol) }
                        .accessibilityHint(badge.detail)
                    }
                }
            }
            Section("Calendar") {
                if let syncIssue { Label(syncIssue, systemImage: "arrow.clockwise").foregroundStyle(NexusTheme.danger) }
                if let sessionNotice { Text(sessionNotice).font(.callout) }
                Picker("Sessions", selection: $scope) {
                    ForEach(ConnectedBooking.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                Picker("Show sessions", selection: $period) {
                    ForEach(Period.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                if period != .all { DatePicker("Date", selection: $displayDate, displayedComponents: .date) }
                Text("Times in " + calendar.timeZone.identifier).font(.footnote).foregroundStyle(.secondary)
            }
            Section(page == .desk ? "Booking requests and sessions" : "My sessions") {
                let visible = sessions.filter { $0.overlaps(interval) && scope.includes($0, now: now) }
                if loaded && visible.isEmpty { Text("No sessions in this period.").foregroundStyle(.secondary) }
                ForEach(visible) { booking in sessionRow(booking) }
            }
            .task(id: pollingPage) {
                guard let watched = pollingPage else { return }
                await followChanges(on: watched)
            }
            .confirmationDialog("Cancel this session?", isPresented: Binding(
                get: { cancelBooking != nil }, set: { if !$0 { cancelBooking = nil } }),
                presenting: cancelBooking) { booking in
                    Button("Cancel session", role: .destructive) { change(booking, .cancel) }
                } message: { _ in Text("The opening will be available to book again.") }
            if page == .desk { availability }
        }
    }

    @ViewBuilder private var browser: some View {
        if let coach {
            Section(coach.name) {
                Label(coach.game, systemImage: "gamecontroller")
                PublicCoachAchievements(account: model.account, uid: coach.id)
                if let headline = coach.headline { Text(headline) }
                Text(coach.hourlyFils.map { CoachingListing.amount($0) + " / hour" } ?? "Hourly rate not listed").foregroundStyle(NexusTheme.secondary)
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
                    if let rate = coach.hourlyFils, let price = FirebaseBookingService.quote(hourlyFils: rate, minutes: opening.minutes) {
                        LabeledContent("Session price", value: CoachingListing.amount(price))
                    }
                    Button("Confirm booking") { confirming = true }
                        .disabled(draft.focus.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.focus.unicodeScalars.count > 160)
                }
                .confirmationDialog("Confirm booking", isPresented: $confirming, titleVisibility: .visible) {
                    Button("Send booking request") {
                        model.perform {
                            do {
                                receipt = try await model.bookings.reserve(requestID: draft.requestID, coachUID: coach.id,
                                    slotID: opening.id, start: opening.start, minutes: opening.minutes, focus: draft.focus, hourlyFils: coach.hourlyFils)
                            } catch BookingServiceIssue.rateChanged {
                                self.coach = try await model.bookings.coach(id: coach.id)
                                availabilityNotice = BookingServiceIssue.rateChanged.localizedDescription
                                return nil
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
                            return nil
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
                            if let headline = item.headline { Text(headline).font(.subheadline) }
                            if let rate = item.hourlyFils { Text(CoachingListing.amount(rate) + " / hour").font(.caption.monospacedDigit()) }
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
            Button((editingOpening == nil ? "Publish " : "Save opening for ") + start.formatted(date: .abbreviated, time: .shortened)) {
                model.perform {
                    if let editingOpening {
                        try await model.bookings.editOpening(editingOpening, start: start, minutes: minutes)
                        self.editingOpening = nil
                    } else {
                        try await model.bookings.publish(start: start, minutes: minutes)
                    }
                    openings = try await model.bookings.openings(coach: account.userID)
                    return "Availability saved."
                }
            }
            if editingOpening != nil {
                Button("Cancel editing") { editingOpening = nil; publishDate = .now.addingTimeInterval(86400) }
            }
            ForEach(openings) { item in
                HStack {
                    Text(slotLabel(item))
                    Spacer()
                    Button("Edit") { editingOpening = item; publishDate = item.start; minutes = item.minutes }
                        .buttonStyle(.borderless)
                    Button("Withdraw") {
                        model.perform {
                            try await model.bookings.withdraw(opening: item)
                            openings.removeAll { $0.id == item.id }
                            if editingOpening?.id == item.id { editingOpening = nil }
                            return "Opening withdrawn."
                        }
                    }.buttonStyle(.borderless)
                }
            }
        }
    }

    private func sessionRow(_ booking: ConnectedBooking) -> some View {
        let date = Date(timeIntervalSince1970: Double(booking.startEpoch))
        let other = page == .desk ? booking.playerUID : booking.coachUID
        return VStack(alignment: .leading, spacing: 6) {
            Text(booking.focus).font(.headline)
            if let price = booking.priceFils { LabeledContent("Session price", value: CoachingListing.amount(price)) }
            Text(date, format: .dateTime.weekday(.abbreviated).month().day())
            Text(CoachingDates.windowLabel(start: date, end: booking.end, calendar: calendar))
            Text(page == .desk ? "Player " + other : "Coach " + (coaches.first { $0.id == other }?.name ?? other))
                .font(.footnote).foregroundStyle(.secondary)
            let status = booking.statusLabel(at: now)
            let confirmed = booking.status == "confirmed"
            Label(status, systemImage: confirmed ? "checkmark.circle.fill" : booking.status == "requested" ? "clock" : "calendar")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(confirmed ? NexusTheme.accent : NexusTheme.text)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background((confirmed ? NexusTheme.accent : NexusTheme.secondary).opacity(0.12), in: Capsule())
                .accessibilityLabel("Status: " + status)
                .id(status)
                .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .bottom)))
            Button(confirmed ? "Details and practice plan" : "Session details") { detailBooking = booking }.buttonStyle(.bordered)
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
                Button("Decline request", role: .destructive) { declineBooking = booking }.buttonStyle(.bordered)
            }
            if booking.previousStart == nil && page == .desk && booking.status == "confirmed" && date.addingTimeInterval(Double(booking.minutes * 60)) <= .now {
                Button("Mark completed") { change(booking, .complete) }.buttonStyle(.bordered)
            }
            if booking.previousStart == nil && ["requested", "confirmed"].contains(booking.status) && date > .now {
                Button("Reschedule") { moving = booking }.buttonStyle(.bordered)
                if page != .desk || booking.status == "confirmed" {
                    Button("Cancel session", role: .destructive) { cancelBooking = booking }.buttonStyle(.bordered)
                }
            }
        }.padding(.vertical, 6)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: booking.status)
    }

    private func slotLabel(_ item: FirebaseBookingService.Opening) -> String {
        item.start.formatted(date: .abbreviated, time: .omitted) + " · " +
            CoachingDates.windowLabel(start: item.start, end: item.start.addingTimeInterval(Double(item.minutes * 60)), calendar: calendar)
    }

    private func resetRequest() {
        draft = FirebaseBookingService.Draft(); confirming = false; availabilityNotice = nil
    }

    private func change(_ booking: ConnectedBooking, _ action: FirebaseBookingService.Action) {
        model.perform {
            syncGeneration = UUID()
            let saved = try await model.bookings.change(booking, to: action)
            apply(sessions.map { $0.id == saved.id ? saved : $0 })
            if action == .cancel || action == .decline { scope = .all }
            if (action == .cancel || action == .decline) && page == .desk { openings = try await model.bookings.openings(coach: account.userID) }
            return "Session \(saved.status)."
        }
    }

    private var pollingPage: Page? {
        guard page != .browse, phase == .active, detailBooking == nil, moving == nil, editingOffer == nil,
              declineBooking == nil, cancelBooking == nil else { return nil }
        return page
    }

    private func apply(_ fresh: [ConnectedBooking]) {
        let previous = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for booking in fresh {
            guard let old = previous[booking.id] else { continue }
            if booking.newlyConfirmed(since: old) { confirmationCount += 1 }
            if booking.status != old.status || booking.start != old.start {
                sessionNotice = booking.focus + " · " + booking.statusLabel(at: .now) + " · " +
                    booking.start.formatted(date: .abbreviated, time: .shortened)
            }
        }
        sessions = fresh
        syncIssue = nil
        now = .now
    }

    private func followChanges(on watched: Page) async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard !model.busy, loaded else { continue }
            let generation = syncGeneration
            do {
                let current = try await model.bookings.sessions(asCoach: watched == .desk)
                guard !Task.isCancelled, pollingPage == watched, generation == syncGeneration, !model.busy else { continue }
                if watched == .desk && (current != sessions || syncIssue != nil) {
                    let available = try await model.bookings.openings(coach: account.userID)
                    guard !Task.isCancelled, pollingPage == watched, generation == syncGeneration, !model.busy else { continue }
                    openings = available
                }
                if current != sessions || syncIssue != nil { apply(current) }
                else { now = .now }
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled, generation == syncGeneration, pollingPage == watched else { continue }
                if model.account.identity == nil { model.endSession(); return }
                syncIssue = "Calendar update failed. Check your connection and tap Refresh."
            }
        }
    }

    private func refresh() {
        model.perform {
            syncGeneration = UUID()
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
                if page != .browse { apply(try await model.bookings.sessions(asCoach: page == .desk)) }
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
                        if let rate = booking.hourlyFils, let price = FirebaseBookingService.quote(hourlyFils: rate, minutes: selection.minutes) {
                            LabeledContent("New session price", value: CoachingListing.amount(price))
                        }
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

@MainActor
private struct CoachingOfferEditor: View {
    let service: FirebaseBookingService
    let original: FirebaseBookingService.Coach
    @Environment(\.dismiss) private var dismiss
    @State private var headline: String
    @State private var amount: String
    @State private var busy = false
    @State private var notice: String?

    init(service: FirebaseBookingService, original: FirebaseBookingService.Coach) {
        self.service = service
        self.original = original
        _headline = State(initialValue: original.headline ?? "")
        _amount = State(initialValue: original.hourlyFils.map { String(CoachingListing.amount($0).dropFirst(3)) } ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Public coaching offer") {
                    TextField("What players can practise", text: $headline)
                    TextField("Hourly rate in BD", text: $amount).keyboardType(.decimalPad)
                    if let rate = FirebaseBookingService.rateFils(amount), let price = FirebaseBookingService.quote(hourlyFils: rate, minutes: 45) {
                        LabeledContent("45-minute session", value: CoachingListing.amount(price))
                    }
                }
                if let notice { Text(notice).foregroundStyle(NexusTheme.danger) }
                Button("Save offer") {
                    guard let rate = FirebaseBookingService.rateFils(amount) else { return }
                    busy = true
                    Task {
                        do { _ = try await service.saveOffer(original, headline: headline, hourlyFils: rate); dismiss() }
                        catch { notice = error.localizedDescription }
                        busy = false
                    }
                }.disabled(headline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || headline.unicodeScalars.count > 160
                           || FirebaseBookingService.rateFils(amount) == nil)
            }
            .disabled(busy).interactiveDismissDisabled(busy)
            .navigationTitle("Coaching offer").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(busy) } }
        }
    }
}
