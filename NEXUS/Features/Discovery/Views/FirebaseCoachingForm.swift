import Foundation
import SwiftUI

@MainActor
struct FirebaseCoachingForm: View {
    let model: FirebaseWorkspaceModel
    let account: ExternalIdentity
    let header: WorkspaceFormHeader
    let openMessages: (String) -> Void

    /// Owned by the account desk. Only navigation and the unsent request
    /// survive a tab change. Receipts, authorisation and live slots reload.
    struct Context {
        var page: Page = .browse
        var coach: FirebaseBookingService.Coach?
        var draft: FirebaseBookingService.Draft = .init()
        var scope: ConnectedBooking.Scope = .all
        var requestsOnly: Bool = false
        var search: String = ""
        var game: String?
        var period: Period = .all
        var displayDate: Date = .now
    }

    enum Page: String, CaseIterable {
        case browse = "Browse coaches", mine = "My sessions", desk = "Coach dashboard"
    }
    enum Period: String, CaseIterable { case day = "Day", week = "Week", all = "All" }
    private enum Exit { case directory, page(Page) }
    @State private var proposedExit: Exit?
    @Binding private var page: Page
    @State private var coaches: [FirebaseBookingService.Coach] = []
    @Binding private var coach: FirebaseBookingService.Coach?
    @State private var openings: [FirebaseBookingService.Opening] = []
    @Binding private var draft: FirebaseBookingService.Draft
    @State private var availabilityNotice: String?
    @State private var sessions: [ConnectedBooking] = []
    @State private var confirmationCount = 0
    @State private var syncGeneration = UUID()
    @State private var syncIssue: String?
    @State private var sessionNotice: String?
    @State private var receipt: BookingReservationOutcome?
    @Binding private var scope: ConnectedBooking.Scope
    @Binding private var requestsOnly: Bool
    @State private var now = Date.now
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.nexusQuietMotion) private var quiet
    @Binding private var search: String
    @State private var preferences = SquadPreferences()
    @State private var confirming = false
    @Binding private var game: String?
    @State private var withdrawing: FirebaseBookingService.Opening?
    @State private var reviewed: FirebaseBookingService.OfferSnapshot?
    @State private var reviewedFocus = ""
    @State private var reviewedID = UUID()
    @State private var loadingFailed = false
    @FocusState private var editingFocus: Bool
    @State private var publishDate = Date.now.addingTimeInterval(86400)
    @State private var minutes = 45
    @State private var cancelBooking: ConnectedBooking?
    @State private var panel: CoachingPanel?
    @State private var accepting: ConnectedBooking?
    @State private var editingOpening: FirebaseBookingService.Opening?
    @State private var rebooking: ConnectedBooking?
    @State private var loaded = false
    @Environment(\.calendar) private var calendar
    @Binding private var period: Period
    @Binding private var displayDate: Date

    init(model: FirebaseWorkspaceModel, account: ExternalIdentity, header: WorkspaceFormHeader, context: Binding<Context>,
         openMessages: @escaping (String) -> Void) {
        self.model = model
        self.account = account
        self.header = header
        self.openMessages = openMessages
        _page = context.page
        _coach = context.coach
        _draft = context.draft
        _scope = context.scope
        _requestsOnly = context.requestsOnly
        _search = context.search
        _game = context.game
        _period = context.period
        _displayDate = context.displayDate
    }

    private var interval: DateInterval? {
        switch period {
        case .all: return nil
        case .day: return calendar.dateInterval(of: .day, for: displayDate)
        case .week: return calendar.dateInterval(of: .weekOfYear, for: displayDate)
        }
    }

    private func requestExit(_ target: Exit) {
        editingFocus = false
        if coach != nil && draft.needsDiscard { proposedExit = target }
        else { leaveProfile(target) }
    }

    private func leaveProfile(_ target: Exit) {
        switch target {
        case .directory:
            coach = nil
            openings = []
            resetRequest()
            loaded = false
            refresh()
        case .page(let next):
            page = next
        }
    }

    private var navigation: some View {
        Section {
            Picker("Coaching", selection: Binding(get: { page }, set: { next in
                if next != page { requestExit(.page(next)) }
            })) {
                ForEach(Page.allCases.filter { $0 != .desk || account.isCoach }, id: \.self) {
                    Text($0.rawValue).tag($0)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("sessions.page")
            Button("Refresh", systemImage: "arrow.clockwise") { refresh() }
                .accessibilityIdentifier("sessions.refresh")
            if !loaded && !loadingFailed && model.busy { ProgressView("Checking your calendar") }
            if loadingFailed && !model.busy {
                Label("Couldn’t update coaching. Tap Refresh to check the current schedule.", systemImage: "wifi.exclamationmark")
                    .font(.subheadline).foregroundStyle(NexusTheme.danger)
            }
        }
        .alert("Discard this request?", isPresented: Binding(
            get: { proposedExit != nil }, set: { if !$0 { proposedExit = nil } }), presenting: proposedExit) { target in
                Button("Discard request", role: .destructive) { leaveProfile(target) }
                Button("Keep editing", role: .cancel) {}
            } message: { _ in
                Text("Your selected time and training focus will be cleared. No request has been sent.")
            }
    }

    var body: some View {
        Form {
            header
            navigation
            calendarSections
        }
        .modifier(WorkspaceDetailBack(
            title: "Back to coaches", identifier: "coaches.navigationBack",
            visible: page == .browse && coach != nil,
            enabled: !model.busy && proposedExit == nil && !confirming,
            allowsRetap: !draft.needsDiscard,
            action: { requestExit(.directory) }
        ))
        .sensoryFeedback(.success, trigger: confirmationCount)
        // A Form can recycle the picker section while a distant booking is visible.
        // Present once from the Form, never from that section or its individual rows.
        .studioSheet(item: $panel, onDismiss: { refresh() }) { destination in
            panelContent(destination)
        }
        .task(id: pollingPage) {
            guard let watched = pollingPage else { return }
            await followChanges(on: watched)
        }
        .confirmationDialog("Withdraw this opening?", isPresented: Binding(get: { withdrawing != nil },
            set: { if !$0 { withdrawing = nil } }), titleVisibility: .visible, presenting: withdrawing) { item in
            Button("Withdraw opening", role: .destructive) {
                model.perform {
                    try await model.bookings.withdraw(opening: item)
                    openings.removeAll { $0.id == item.id }
                    if editingOpening?.id == item.id { editingOpening = nil }
                    return "Opening withdrawn."
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in Text(slotLabel(item) + "\nThis time will no longer be available to players.") }
        .onAppear { if !loaded && !loadingFailed { refresh() } }
        .onChange(of: page) { _, _ in
            sessions = []; openings = []; coach = nil; editingOpening = nil
            period = .all; scope = .all; requestsOnly = false; syncIssue = nil; sessionNotice = nil
            if page == .mine, let receipt {
                sessions = [receipt.booking]
                sessionNotice = receipt.replayed ? "Your existing session is shown below." : "Request sent to your coach."
            }
            receipt = nil
            loaded = false; loadingFailed = false; resetRequest()
            if let rebooking, page == .browse {
                coach = coaches.first { $0.id == rebooking.coachUID }
                draft.focus = rebooking.focus
                availabilityNotice = "Pick another opening. Your training focus is saved."
            }
            rebooking = nil
            refresh()
        }
    }

    @ViewBuilder private func panelContent(_ destination: CoachingPanel) -> some View {
        switch destination {
        case .details(let booking):
            ConnectedPracticeSessionDetails(model: model, bookingID: booking.id, listing: listing(for: booking))
        case .move(let booking):
            RescheduleSessionForm(service: model.bookings, booking: booking, listing: listing(for: booking)) { saved in
                if let index = sessions.firstIndex(where: { $0.id == saved.id }) { sessions[index] = saved }
                period = .all
                scope = .all
                sessionNotice = saved.hasProposal ? "Time proposed. Your original time stays reserved." :
                    (saved.previousStart != nil ? "Finish releasing the previous time." : "New time requested. Your coach will review it.")
                syncGeneration = UUID()
            }
        case .offer(let listing):
            CoachingOfferEditor(service: model.bookings, original: listing)
        case .decline(let booking):
            BookingDeclineForm(service: model.bookings, booking: booking) { saved in
                scope = .all
                requestsOnly = false
                syncGeneration = UUID()
                apply(sessions.map { $0.id == saved.id ? saved : $0 })
            }
        }
    }

    @ViewBuilder private var calendarSections: some View {
        if page == .browse {
            browser
        } else {
            if page == .desk && loaded { deskSummary }
            Section("Calendar") {
                if let syncIssue { Label(syncIssue, systemImage: "arrow.clockwise").foregroundStyle(NexusTheme.danger) }
                if let sessionNotice { Text(sessionNotice).font(.callout) }
                if requestsOnly {
                    Button("Show all sessions", systemImage: "xmark.circle") { requestsOnly = false; scope = .all; period = .all }
                }
                Picker("Sessions", selection: $scope) {
                    ForEach(ConnectedBooking.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.nexusSelection()
                Picker("Show sessions", selection: $period) {
                    ForEach(Period.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.nexusSelection()
                if period != .all { DatePicker("Date", selection: $displayDate, displayedComponents: .date) }
                Text("Times in " + calendar.timeZone.identifier).font(.footnote).foregroundStyle(NexusTheme.secondary)
            }
            Section(page == .desk ? "Booking requests and sessions" : "My sessions") {
                let visible = displayedSessions
                if loaded && visible.isEmpty {
                    Text(requestsOnly ? "No requests are waiting for your answer." : "No sessions in this period.")
                        .foregroundStyle(NexusTheme.secondary)
                }
                ForEach(visible) { booking in sessionRow(booking) }
            }
            .alert("Accept this request?", isPresented: Binding(
                get: { accepting != nil }, set: { if !$0 { accepting = nil } }),
                presenting: accepting) { requested in
                Button("Confirm session") { change(requested, .confirm) }
                    .disabled(requested.start <= .now || requested.hasProposal)
                Button("Cancel", role: .cancel) {}
            } message: { requested in
                Text(sessionSummary(requested) + "\nThis confirms the time on both calendars.")
            }
            .confirmationDialog("Cancel this session?", isPresented: Binding(
                get: { cancelBooking != nil }, set: { if !$0 { cancelBooking = nil } }),
                presenting: cancelBooking) { booking in
                    Button("Cancel session", role: .destructive) { change(booking, .cancel) }
                } message: { item in
                    Text(sessionSummary(item) + "\nThe opening will be available to book again.")
                }
            if page == .desk && loaded {
                availability
                studioTools
            }
        }
    }

    @ViewBuilder private var deskSummary: some View {
        let pending = sessions.filter { $0.status == "requested" && !$0.hasProposal && $0.start > now }
        let waiting = sessions.filter { $0.hasProposal && $0.start > now }
        let upcoming = sessions.filter { $0.status == "confirmed" && $0.end > now }
        Section {
            StudioHeading(symbol: "calendar.badge.clock", eyebrow: "Coach studio",
                title: pending.isEmpty ? "No requests waiting" : pending.count == 1 ? "1 request to review" : "\(pending.count) requests to review",
                detail: "\(upcoming.count) confirmed · \(waiting.count) awaiting a player response")
                .padding(.vertical, 4)
            if !pending.isEmpty {
                Button("Review requests") { scope = .upcoming; period = .all; requestsOnly = true }
                    .accessibilityIdentifier("studio.requests").buttonStyle(StudioAction())
            }
            if let next = upcoming.min(by: { ($0.startEpoch, $0.id) < ($1.startEpoch, $1.id) }) {
                Button { present(.details(next)) } label: {
                    StudioCaseRow(symbol: "calendar", title: next.focus,
                        context: next.start.formatted(date: .abbreviated, time: .shortened) + " · " + calendar.timeZone.identifier,
                        status: "Next session")
                }.accessibilityIdentifier("studio.next")
            }
        }
        .listRowBackground(NexusTheme.surface)
    }

    @ViewBuilder private var studioTools: some View {
        if let listing = coaches.first(where: { $0.id == account.userID }) {
            Section("Your coaching offer") {
                if let rate = listing.hourlyFils {
                    Text(CoachingListing.amount(rate) + " / hour").font(.headline.monospacedDigit())
                } else { Text("Publish your rate before players can request a session.") }
                Button(listing.headline == nil ? "Publish coaching offer" : "Edit coaching offer") { present(.offer(listing)) }
                    .accessibilityIdentifier("studio.offer")
            }
        }
        Section {
            NavigationLink { ConnectedCoachLibrary(account: model.account) } label: {
                Label("Practice library", systemImage: "book")
            }.accessibilityIdentifier("studio.library")
        } footer: {
            Text("Saved on this device. Attach a plan to a confirmed session to share it with that player.")
        }
        Section("Achievements") {
            let durations = ConnectedBooking.completedMinutes(for: account.userID, sessions: sessions)
            let positive = sessions.filter { $0.status == "completed" && ($0.rating ?? 0) >= 4 }.count
            let progress = CoachingMilestone.progress(completedMinutes: durations)
            ForEach(progress + [CoachingMilestone.recommendation(positiveReviews: positive)]) { badge in
                CoachAchievementRow(badge: badge)
            }
        }
    }

    @ViewBuilder private var browser: some View {
        if let coach {
            if loaded && !loadingFailed { profile(coach) }
            else {
                Section {
                    Button("Back to coaches") { requestExit(.directory) }
                        .accessibilityIdentifier("coaches.back")
                    if !loadingFailed { ProgressView("Checking offer and openings") }
                    if draft.needsDiscard {
                        Text("Your request is kept here until you send or discard it.")
                            .font(.footnote).foregroundStyle(NexusTheme.secondary)
                    }
                }
            }
        } else { directory }
    }

    @ViewBuilder private var directory: some View {
        let games = Set(coaches.filter { $0.id != account.userID }.map(\.game)).sorted()
        let ranked = preferences.coaches(coaches, viewer: account.userID, search: search)
        let visible = ranked.filter { game == nil || $0.game == game }
        Section {
            TextField("Search coach or game", text: $search)
                .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
                .accessibilityIdentifier("coaches.search")
            if !games.isEmpty {
                Picker("Game", selection: $game) {
                    Text("All games").tag(nil as String?)
                    ForEach(games, id: \.self) { Text($0).tag(Optional($0)) }
                }
            }
            Text(model.account.configuration.isEmulator ? "Practice rates only. No payment is taken." : "Prices in BD. No payment is taken.")
                .font(.footnote).foregroundStyle(NexusTheme.secondary)
            if loaded && visible.isEmpty {
                Text(search.isEmpty && game == nil ? "No coaches are available yet." : "No matching coaches.")
                    .foregroundStyle(NexusTheme.secondary)
                if !search.isEmpty || game != nil { Button("Clear filters") { search = ""; game = nil } }
            }
        }
        Section("Coach directory") {
            ForEach(visible) { item in
                Button {
                    coach = item; loaded = false; openings = []; resetRequest(); refresh()
                } label: {
                    DirectoryCoachRow(service: model.bookings, listing: item, reload: syncGeneration,
                        context: preferences.matching.match(game: item.game).reasons.joined(separator: " · "),
                        featured: item.id == visible.first?.id)
                }
                .accessibilityIdentifier("coaches.profile." + item.id)
                .accessibilityHint("View coaching experience and available times")
                .listRowBackground(NexusTheme.surface)
            }
        }
    }

    @ViewBuilder private func profile(_ selected: FirebaseBookingService.Coach) -> some View {
        Section {
            Button("Back to coaches") {
                requestExit(.directory)
            }.accessibilityIdentifier("coaches.back")
            StudioHeading(symbol: "checkmark.seal.fill", eyebrow: selected.game + " · Verified coach",
                          title: selected.name, detail: selected.headline ?? "")
            PublicCoachAchievements(account: model.account, uid: selected.id)
            if let rate = selected.hourlyFils {
                Text(CoachingListing.amount(rate) + " / hour").font(.headline.monospacedDigit())
            } else { Label("Rate unavailable · Booking paused", systemImage: "pause.circle") }
            if let syncIssue {
                Label(syncIssue, systemImage: "wifi.exclamationmark")
                    .font(.footnote).foregroundStyle(NexusTheme.gold)
            }
            Button("Message coach", systemImage: "bubble.left") {
                editingFocus = false
                openMessages(selected.id)
            }
                .accessibilityIdentifier("coach.message")
        }
        .task(id: watchedListing) {
            if let id = watchedListing { await followListing(id) }
        }
        if selected.hourlyFils != nil {
            Section("Choose an opening") {
                Text("Times in " + calendar.timeZone.identifier).font(.footnote).foregroundStyle(NexusTheme.secondary)
                if let availabilityNotice { Text(availabilityNotice).foregroundStyle(NexusTheme.secondary) }
                if loaded && syncIssue == nil && openings.isEmpty {
                    Text("No upcoming openings.").foregroundStyle(NexusTheme.secondary)
                }
                ForEach(openings) { item in
                    Button {
                        draft.opening = item; availabilityNotice = nil
                    } label: {
                        Label(slotLabel(item) + " · \(item.minutes) min",
                              systemImage: draft.opening == item ? "checkmark.circle.fill" : "circle")
                            .frame(minHeight: 44).multilineTextAlignment(.leading)
                    }
                    .accessibilityAddTraits(draft.opening == item ? .isSelected : [])
                    .accessibilityIdentifier("booking.slot." + item.id)
                }
            }
            if let opening = draft.opening { review(selected, opening) }
        }
    }

    @ViewBuilder private func review(_ coach: FirebaseBookingService.Coach, _ opening: FirebaseBookingService.Opening) -> some View {
        let terms = FirebaseBookingService.OfferSnapshot(viewer: account.userID, coach: coach, opening: opening)
        let text = draft.focus.trimmingCharacters(in: .whitespacesAndNewlines)
        Section("Training focus") {
            TextField("What would you like to practise?", text: $draft.focus, axis: .vertical)
                .lineLimit(2...5).focused($editingFocus).accessibilityIdentifier("booking.focus")
                .toolbar {
                    if editingFocus {
                        ToolbarItemGroup(placement: .keyboard) {
                            Spacer()
                            Button("Done") { editingFocus = false }.accessibilityIdentifier("booking.keyboardDone")
                        }
                    }
                }
            Text("\(text.unicodeScalars.count) / 160").font(.caption).foregroundStyle(NexusTheme.secondary)
            if opening.start <= .now {
                Label("This time has passed. Refresh to choose another opening.", systemImage: "clock.badge.exclamationmark")
                    .font(.subheadline).foregroundStyle(NexusTheme.gold)
            }
            if let rate = coach.hourlyFils, let price = terms.total {
                StudioPrice(hourly: rate, minutes: opening.minutes, total: price)
            }
            Text("Your coach will review this request. You’ll see their decision in My sessions.")
                .font(.footnote).foregroundStyle(NexusTheme.secondary)
            Button("Review booking") {
                editingFocus = false
                reviewed = terms; reviewedFocus = text; reviewedID = draft.requestID; confirming = true
            }
            .buttonStyle(StudioAction()).accessibilityIdentifier("booking.review")
            .disabled(!(1...160).contains(text.unicodeScalars.count) || !loaded || loadingFailed ||
                      !terms.isCurrent(listing: coach, opening: opening, now: .now))
        }
        .confirmationDialog("Confirm booking", isPresented: $confirming, titleVisibility: .visible, presenting: reviewed) { terms in
            Button("Send booking request") { send(terms, id: reviewedID, focus: reviewedFocus) }
            Button("Cancel", role: .cancel) {}
        } message: { terms in
            Text(bookingSummary(terms.coach, terms.opening))
        }
    }

    private func send(_ terms: FirebaseBookingService.OfferSnapshot, id: UUID, focus: String) {
        let listing = terms.coach
        let opening = terms.opening
        guard !model.busy, loaded, !loadingFailed, id == draft.requestID,
              focus == draft.focus.trimmingCharacters(in: .whitespacesAndNewlines),
              terms.viewer == account.userID, model.account.identity?.userID == terms.viewer,
              self.coach == listing, draft.opening == opening, draft.opening?.version == opening.version else {
            availabilityNotice = "This request changed. Review it again before sending."
            return
        }
        model.perform {
            do {
                let saved = try await model.bookings.reserve(requestID: id, coachUID: listing.id,
                    slotID: opening.id, start: opening.start, minutes: opening.minutes, focus: focus,
                    hourlyFils: listing.hourlyFils, reviewing: terms)
                guard model.account.identity?.userID == account.userID else { throw IdentityIssue.signInAgain }
                receipt = saved
                resetRequest(); self.coach = nil; page = .mine
            } catch let issue as BookingServiceIssue where issue == .rateChanged || issue == .slotUnavailable {
                draft.opening = nil; openings = []; loaded = false
                availabilityNotice = issue == .rateChanged ? issue.localizedDescription :
                    "This opening changed. Choose again. Your training focus is saved."
                try await reloadProfile(listing)
            }
            return nil
        }
    }

    private var availability: some View {
        Section("Availability") {
            DatePicker("Start time", selection: $publishDate, in: Date.now...)
            Picker("Duration", selection: $minutes) {
                ForEach([30, 45, 60], id: \.self) { Text("\($0) minutes").tag($0) }
            }
            let start = FirebaseBookingService.publicationStart(publishDate)
            Text("Times use \(TimeZone.current.identifier). Openings start on the quarter hour.")
                .font(.footnote).foregroundStyle(NexusTheme.secondary)
            if start <= Date.now {
                NexusFeedback(message: "Choose a future start time.", problem: true)
            }
            Button((editingOpening == nil ? "Publish " : "Save opening for ") + start.formatted(date: .abbreviated, time: .shortened)) {
                model.perform {
                    try await model.bookings.saveAvailability(replacing: editingOpening, start: start, minutes: minutes)
                    editingOpening = nil
                    openings = try await model.bookings.openings(coach: account.userID)
                    return "Availability saved."
                }
            }
            .buttonStyle(StudioAction())
            .disabled(start <= Date.now)
            .accessibilityIdentifier("studio.publishOpening")
            if editingOpening != nil {
                Button("Cancel editing") { editingOpening = nil; publishDate = .now.addingTimeInterval(86400) }
            }
            ForEach(openings) { item in
                VStack(alignment: .leading, spacing: 6) {
                    Text(slotLabel(item)).font(.headline)
                    StudioPair {
                        Button("Edit") { editingOpening = item; publishDate = item.start; minutes = item.minutes }
                            .accessibilityLabel("Edit opening " + slotLabel(item))
                            .accessibilityIdentifier("studio.edit." + item.id)
                    } second: {
                        Button("Withdraw", role: .destructive) { withdrawing = item }
                            .accessibilityLabel("Withdraw opening " + slotLabel(item))
                            .accessibilityIdentifier("studio.withdraw." + item.id)
                    }.buttonStyle(.bordered).controlSize(.large)
                }
            }
        }
    }

    private func listing(for booking: ConnectedBooking) -> FirebaseBookingService.Coach? {
        guard booking.playerUID == account.userID else { return nil }
        return coaches.first { $0.id == booking.coachUID }
    }

    private func sessionSummary(_ booking: ConnectedBooking) -> String {
        let date = booking.start.formatted(date: .abbreviated, time: .omitted)
        let window = CoachingDates.windowLabel(start: booking.start, end: booking.end, calendar: calendar)
        let person = booking.participantTitle(for: account.userID, listing: listing(for: booking))
        return [booking.focus, person, date + " · " + window, calendar.timeZone.identifier]
            .compactMap { $0 }.joined(separator: "\n")
    }

    private func sessionRow(_ booking: ConnectedBooking) -> some View {
        let date = Date(timeIntervalSince1970: Double(booking.startEpoch))
        let other = page == .desk ? booking.playerUID : booking.coachUID
        return VStack(alignment: .leading, spacing: 6) {
            Text(booking.focus).font(.headline)
            if let price = booking.priceFils { LabeledContent("Session price", value: CoachingListing.amount(price)) }
            Text(date, format: .dateTime.weekday(.abbreviated).month().day())
            Text(CoachingDates.windowLabel(start: date, end: booking.end, calendar: calendar))
            BookingParticipantLine(service: model.bookings, booking: booking,
                                   listing: listing(for: booking), revision: syncGeneration)
            let status = booking.statusLabel(at: now)
            let confirmed = booking.status == "confirmed"
            Label(status, systemImage: confirmed ? "checkmark.circle.fill" : booking.status == "requested" ? "clock" : "calendar")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(confirmed ? NexusTheme.accent : NexusTheme.text)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background((confirmed ? NexusTheme.accent : NexusTheme.secondary).opacity(0.12), in: Capsule())
                .accessibilityLabel("Status: " + status)
                .accessibilityIdentifier("sessions.status." + booking.id)
                .id(status)
                .transition(reduceMotion || quiet ? .identity : .opacity.combined(with: .move(edge: .bottom)))
            if booking.status == "declined" {
                if let reason = booking.declineReason {
                    Text("Coach’s reason").font(.subheadline.bold())
                    Text(reason).textSelection(.enabled)
                }
                if page == .mine && coaches.contains(where: { $0.id == booking.coachUID }) {
                    Button("Choose another time") { rebooking = booking; page = .browse }.buttonStyle(.bordered)
                }
            }
            if booking.hasProposal {
                ProposedSessionPanel(booking: booking, coach: page == .desk, now: now) { accept in
                    respond(to: booking, accepting: accept)
                }
            } else if booking.start > now && ["requested","confirmed"].contains(booking.status) {
                if booking.proposalState == "declined" { Text("Player declined the proposed time.").font(.callout) }
                if booking.proposalState == "withdrawn" { Text("Coach withdrew the proposed time.").font(.callout) }
            }
            Button(page == .desk ? "Message player" : "Message coach", systemImage: "bubble.left") {
                guard booking.counterpart(for: account.userID) == other, model.account.identity?.userID == account.userID else { return }
                openMessages(other)
            }.buttonStyle(.borderless).frame(minHeight: 44)
            Button(confirmed ? "Details and practice plan" : "Session details") { present(.details(booking)) }
                .buttonStyle(.bordered).accessibilityIdentifier("sessions.details." + booking.id)
            if booking.previousStart != nil {
                Button("Finish releasing previous time") {
                    model.perform {
                        let saved = try await model.bookings.finishReschedule(booking)
                        if let index = sessions.firstIndex(where: { $0.id == saved.id }) { sessions[index] = saved }
                        return "Previous time released."
                    }
                }.buttonStyle(.bordered)
            }
            if !booking.hasProposal && booking.previousStart == nil && page == .desk && booking.status == "requested" && date > .now {
                Button("Accept request") { accepting = booking }
                    .buttonStyle(StudioAction()).accessibilityIdentifier("sessions.accept." + booking.id)
                Button("Decline request", role: .destructive) { present(.decline(booking)) }.buttonStyle(.bordered)
                    .accessibilityIdentifier("sessions.decline." + booking.id)
            }
            if booking.previousStart == nil && page == .desk && booking.status == "confirmed" && date.addingTimeInterval(Double(booking.minutes * 60)) <= .now {
                Button("Mark completed") { change(booking, .complete) }.buttonStyle(.bordered)
            }
            if booking.previousStart == nil && ["requested", "confirmed"].contains(booking.status) && date > .now {
                if !booking.hasProposal {
                    Button {
                        present(.move(booking))
                    } label: {
                        Label(page == .desk ? "Propose a new time" : "Reschedule", systemImage: "calendar.badge.clock")
                    }
                    .buttonStyle(StudioAction())
                    .accessibilityIdentifier("sessions.reschedule." + booking.id)
                }
                if page != .desk || booking.status == "confirmed" {
                    Button("Cancel session", role: .destructive) { cancelBooking = booking }.buttonStyle(.bordered)
                }
            }
        }.padding(.vertical, 6)
            .animation(reduceMotion || quiet ? nil : .easeOut(duration: 0.22), value: booking.status)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sessions.item." + booking.id)
    }

    private func bookingSummary(_ coach: FirebaseBookingService.Coach, _ opening: FirebaseBookingService.Opening) -> String {
        var lines = [coach.name, slotLabel(opening), calendar.timeZone.identifier, reviewedFocus]
        if let rate = coach.hourlyFils, let total = FirebaseBookingService.quote(hourlyFils: rate, minutes: opening.minutes) {
            lines.append(CoachingListing.amount(total) + " for " + String(opening.minutes) + " min")
        }
        lines.append("Request only. No payment.")
        return lines.joined(separator: "\n")
    }

    private func slotLabel(_ item: FirebaseBookingService.Opening) -> String {
        item.start.formatted(date: .abbreviated, time: .omitted) + " · " +
            CoachingDates.windowLabel(start: item.start, end: item.start.addingTimeInterval(Double(item.minutes * 60)), calendar: calendar)
    }

    private func resetRequest() {
        draft = FirebaseBookingService.Draft(); confirming = false; reviewed = nil; reviewedFocus = ""; availabilityNotice = nil
    }

    private func change(_ booking: ConnectedBooking, _ action: FirebaseBookingService.Action) {
        model.perform {
            syncGeneration = UUID()
            let saved = try await model.bookings.change(booking, to: action)
            apply(sessions.map { $0.id == saved.id ? saved : $0 })
            if action == .cancel || action == .decline { scope = .all }
            if requestsOnly && !sessions.contains(where: { $0.status == "requested" && !$0.hasProposal && $0.start > now }) {
                requestsOnly = false
                scope = .all
            }
            if (action == .cancel || action == .decline) && page == .desk { openings = try await model.bookings.openings(coach: account.userID) }
            if action == .complete, saved.status == "completed", !model.account.configuration.isEmulator {
                let updated = try? await model.account.synchronize(.booking, reference: saved.id)
                guard model.identity == account else { return nil }
                if updated != true { return "Session completed. Refresh achievements from the session to retry." }
            }
            return "Session \(saved.status)."
        }
    }

    private func respond(to booking: ConnectedBooking, accepting: Bool) {
        model.perform {
            syncGeneration = UUID()
            let saved: ConnectedBooking
            if accepting { saved = try await model.bookings.acceptProposal(booking) }
            else { saved = try await model.bookings.dismissProposal(booking) }
            apply(sessions.map { $0.id == saved.id ? saved : $0 })
            period = .all
            scope = .all
            if accepting {
                return saved.previousStart == nil ? "New time confirmed on both calendars." : "Finish releasing your previous time."
            }
            return "Proposal closed. Your original time is unchanged."
        }
    }

    private var displayedSessions: [ConnectedBooking] {
        func priority(_ item: ConnectedBooking) -> Int {
            if item.status == "requested" && !item.hasProposal && item.start > now { return 0 }
            if item.hasProposal && item.start > now { return 1 }
            if item.status == "confirmed" && item.end > now { return 2 }
            return 3
        }
        return sessions.filter {
            $0.overlaps(interval) && scope.includes($0, now: now) && (!requestsOnly || priority($0) == 0)
        }.sorted { lhs, rhs in
            let a = priority(lhs), b = priority(rhs)
            if a != b { return a < b }
            if lhs.start == rhs.start { return lhs.id < rhs.id }
            return a == 3 ? lhs.start > rhs.start : lhs.start < rhs.start
        }
    }

    private func present(_ destination: CoachingPanel) {
        guard panel == nil, accepting == nil, cancelBooking == nil, withdrawing == nil else { return }
        panel = destination
    }

    private var pollingPage: Page? {
        // Refresh the underlying calendar, never the in-progress editor or its revision.
        guard page != .browse, phase == .active,
              accepting == nil, cancelBooking == nil, withdrawing == nil else { return nil }
        return page
    }

    private func apply(_ fresh: [ConnectedBooking]) {
        let previous = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for booking in fresh {
            guard let old = previous[booking.id] else { continue }
            if booking.newlyConfirmed(since: old) { confirmationCount += 1 }
            if booking.hasProposal && !old.hasProposal {
                sessionNotice = "New time proposed for " + booking.focus + ". Review the suggestion below."
            }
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

    // Follow only the visible coach. Once a player selects an opening, keep the
    // reviewed terms and request ID for retries. reserve() rechecks both versions.
    private var watchedListing: String? {
        guard page == .browse, phase == .active, loaded, !loadingFailed, !confirming,
              proposedExit == nil, draft.opening == nil else { return nil }
        return coach?.id
    }

    private func followListing(_ id: String) async {
        while !Task.isCancelled {
            // Each opening also checks quarter-hour occupancy for both people.
            // Space these reads farther apart than the lightweight session list.
            do { try await Task.sleep(for: .seconds(syncIssue == nil ? 15 : 30)) } catch { return }
            guard watchedListing == id, model.account.identity?.userID == account.userID else { return }
            guard !model.busy else { continue }
            let generation = syncGeneration
            do {
                let latest = try await model.bookings.coach(id: id)
                let fresh = try await model.bookings.openings(coach: id)
                try Task.checkCancellation()
                guard watchedListing == id, generation == syncGeneration, !model.busy,
                      model.account.identity?.userID == account.userID else { continue }
                coach = latest
                openings = fresh
                syncIssue = nil
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled, watchedListing == id, generation == syncGeneration, !model.busy else { continue }
                syncIssue = "Couldn’t verify availability. Refresh to check again."
                openings = []
            }
        }
    }

    private func reloadProfile(_ listing: FirebaseBookingService.Coach) async throws {
        do {
            let latest = try await model.bookings.coach(id: listing.id)
            let fresh = try await model.bookings.openings(coach: listing.id)
            try Task.checkCancellation()
            guard latest.id == coach?.id, account.userID == model.account.identity?.userID else { return }
            switch draft.revalidate(listing, latest: latest, from: fresh, now: .now) {
            case .changedTerms: availabilityNotice = BookingServiceIssue.rateChanged.localizedDescription
            case .unavailable: availabilityNotice = "That time changed. Your training focus is saved."
            case .unchanged: break
            }
            coach = latest; openings = fresh
            syncIssue = nil
            loaded = true; loadingFailed = false
        } catch {
            // Do not erase a draft on a transient failure. It cannot be
            // confirmed until a successful refresh rechecks both versions.
            loadingFailed = true; openings = []; loaded = false
            throw error
        }
    }

    private func refresh() {
        model.perform {
            syncGeneration = UUID()
            loadingFailed = false
            if page == .browse, let coach {
                try await reloadProfile(coach)
            } else {
                do {
                    if page == .browse { preferences = try await FirebasePrivatePreferences(account: model.account).load().squad }
                    let directory = try await model.bookings.coaches()
                    if page != .browse { apply(try await model.bookings.sessions(asCoach: page == .desk)) }
                    if page == .desk { openings = try await model.bookings.openings(coach: account.userID) }
                    coaches = directory
                    if let game, !directory.contains(where: { $0.game == game }) { self.game = nil }
                    loaded = true
                } catch {
                    loadingFailed = true
                    throw error
                }
            }
            return nil
        }
    }
}

/// Aligned with the roster actually being shown. Cancels when the row leaves
/// the hierarchy. A calendar read failure must not look like a full calendar.
@MainActor private struct DirectoryCoachRow: View {
    let service: FirebaseBookingService
    let listing: FirebaseBookingService.Coach
    let reload: UUID
    let context: String
    let featured: Bool
    @Environment(\.timeZone) private var zone
    @State private var next: FirebaseBookingService.Opening?
    @State private var status = "Checking availability"
    @State private var request = UUID()

    var body: some View {
        StudioCoachCard(name: listing.name, game: listing.game, specialty: listing.headline ?? "",
            context: context, hourlyFils: listing.hourlyFils,
            opening: next.map { StudioCoachCard.next($0.start, minutes: $0.minutes, in: zone) } ?? status,
            featured: featured, verified: true)
            .task(id: reload) {
                let token = UUID()
                request = token
                next = nil; status = "Checking availability"
                guard listing.hourlyFils != nil else { return }
                do {
                    try await Task.sleep(for: .milliseconds(180))
                    let result = try await service.nextOpening(coach: listing.id)
                    guard !Task.isCancelled, request == token else { return }
                    next = result; status = "No upcoming openings"
                } catch {
                    if !Task.isCancelled, request == token { status = "Availability unavailable · Open to retry" }
                }
            }
    }
}

@MainActor
private struct RescheduleSessionForm: View {
    let service: FirebaseBookingService
    let booking: ConnectedBooking
    let listing: FirebaseBookingService.Coach?
    let changed: (ConnectedBooking) -> Void
    private var suggesting: Bool { service.account.identity?.userID == booking.coachUID }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar
    @State private var openings: [FirebaseBookingService.Opening] = []
    @State private var selection: FirebaseBookingService.Opening?
    @State private var reason = ""
    @FocusState private var editing: Bool
    @State private var reviewed: FirebaseBookingService.Opening?
    private var clean: String { reason.trimmingCharacters(in: .whitespacesAndNewlines) }
    @State private var busy = false
    @State private var loaded = false
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Current session") {
                    Text(booking.focus).font(.headline)
                    BookingParticipantLine(service: service, booking: booking, listing: listing)
                    Text(booking.start, format: .dateTime.weekday().month().day())
                    Text(CoachingDates.windowLabel(start: booking.start, end: booking.end, calendar: calendar))
                }
                Section("Choose a new time") {
                    Text("Times in " + calendar.timeZone.identifier).font(.footnote).foregroundStyle(NexusTheme.secondary)
                    if busy { ProgressView() }
                    if loaded && openings.isEmpty { Text("No other openings available.").foregroundStyle(NexusTheme.secondary) }
                    ForEach(openings) { item in
                        Button { selection = item; notice = nil } label: {
                            VStack(alignment: .leading) {
                                Label(item.start.formatted(date: .abbreviated, time: .omitted),
                                      systemImage: item == selection ? "checkmark.circle.fill" : "circle")
                                Text(CoachingDates.windowLabel(start: item.start, end: item.start.addingTimeInterval(Double(item.minutes * 60)),
                                                              calendar: calendar)).font(.subheadline)
                            }
                        }
                        .accessibilityAddTraits(selection == item ? .isSelected : [])
                        .accessibilityIdentifier("booking.move.slot." + item.id)
                    }
                    Button("Refresh openings") { notice = nil; Task { await load() } }
                }
                if let notice { Text(notice).foregroundStyle(NexusTheme.danger) }
                if let selection {
                    Section {
                        if let rate = booking.hourlyFils, let price = FirebaseBookingService.quote(hourlyFils: rate, minutes: selection.minutes) {
                            StudioPrice(hourly: rate, minutes: selection.minutes, total: price)
                        }
                        if suggesting {
                            TextField("Why suggest a new time?", text: $reason, axis: .vertical)
                                .lineLimit(2...6).focused($editing).accessibilityIdentifier("booking.proposal.reason")
                            Text("Your player sees this reason · \(clean.unicodeScalars.count) / 300 · Minimum 8")
                                .font(.footnote).foregroundStyle(NexusTheme.secondary)
                        }
                        Button("Review new time") { editing = false; reviewed = selection }
                            .buttonStyle(StudioAction()).accessibilityIdentifier("booking.move.review")
                            .disabled(!loaded || (suggesting && SharingSafety.decisionReason(clean, limit: 300) == nil))
                    } footer: {
                        Text(service.account.identity?.userID == booking.playerUID
                             ? "Your coach will review the new time. Your training focus and drills stay with this session."
                             : "The player decides. The original time stays reserved until they accept.")
                    }
                }
            }
            .nexusReadingColumn(maximum: 600)
            .scrollDismissesKeyboard(.interactively)
            .confirmationDialog(suggesting ? "Send the proposed time?" : "Move your booking?", isPresented: Binding(
                get: { reviewed != nil }, set: { if !$0 { reviewed = nil } }), titleVisibility: .visible, presenting: reviewed) { choice in
                Button(suggesting ? "Send proposed time" : "Request new time") { Task { await save(choice) } }
                Button("Cancel", role: .cancel) {}
            } message: { choice in
                Text(choice.start.formatted(date: .abbreviated, time: .shortened) + " · " + calendar.timeZone.identifier +
                     (suggesting ? "\nThe original time stays reserved.\n" + clean : "\nThis releases the original time and requests coach confirmation."))
            }
            .disabled(busy)
            .navigationTitle(suggesting ? "Propose a time" : "Reschedule session").navigationBarTitleDisplayMode(.inline)
            .modifier(StudioEditorExit(id: "booking.move", dirty: selection != nil || !clean.isEmpty,
                                       busy: busy, keyboard: editing) { editing = false })
            .task { await load() }
        }
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        loaded = false
        do {
            openings = try await service.openings(coach: booking.coachUID, replacing: booking)
            if let selection, !openings.contains(where: { $0 == selection && $0.version == selection.version }) {
                self.selection = nil
                notice = "The selected opening changed. Choose another time."
            }
            loaded = true
        } catch { notice = error.localizedDescription }
    }

    private func save(_ choice: FirebaseBookingService.Opening) async {
        guard !busy else { return }
        busy = true
        do {
            let saved: ConnectedBooking
            if suggesting { saved = try await service.propose(booking, opening: choice, reason: clean) }
            else { saved = try await service.reschedule(booking, to: choice) }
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
    private enum Field: Hashable { case headline, amount }
    @FocusState private var field: Field?
    @State private var headline: String
    @State private var amount: String
    private var changed: Bool {
        headline != (original.headline ?? "") || amount != (original.hourlyFils.map { String(CoachingListing.amount($0).dropFirst(3)) } ?? "")
    }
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
                        .focused($field, equals: .headline).submitLabel(.next)
                        .onSubmit { field = .amount }.accessibilityIdentifier("offer.headline")
                    Text("\(headline.unicodeScalars.count) / 160").font(.caption.monospacedDigit())
                        .foregroundStyle(headline.unicodeScalars.count > 160 ? NexusTheme.danger : NexusTheme.secondary)
                    TextField("Hourly rate in BD", text: $amount).keyboardType(.decimalPad)
                        .focused($field, equals: .amount).accessibilityIdentifier("offer.amount")
                    if let rate = FirebaseBookingService.rateFils(amount), let price = FirebaseBookingService.quote(hourlyFils: rate, minutes: 45) {
                        Text("45-minute example").font(.subheadline.weight(.medium))
                        StudioPrice(hourly: rate, minutes: 45, total: price)
                    } else {
                        Text("Enter an hourly rate in BD with up to three decimals. Enter zero for a free session.").font(.footnote)
                    }
                }
                if let notice { Text(notice).foregroundStyle(NexusTheme.danger) }
                if busy { ProgressView("Checking published offer") }
                Button("Save offer") {
                    guard !busy, changed, let rate = FirebaseBookingService.rateFils(amount) else { return }
                    field = nil
                    notice = nil
                    busy = true
                    Task {
                        do { _ = try await service.saveOffer(original, headline: headline, hourlyFils: rate); dismiss() }
                        catch { notice = error.localizedDescription }
                        busy = false
                    }
                }
                .buttonStyle(StudioAction()).accessibilityIdentifier("offer.save")
                .disabled(!changed || headline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || headline.unicodeScalars.count > 160
                           || FirebaseBookingService.rateFils(amount) == nil)
            }
            .nexusReadingColumn(maximum: 600).scrollDismissesKeyboard(.interactively)
            .disabled(busy)
            .navigationTitle("Coaching offer").navigationBarTitleDisplayMode(.inline)
            .modifier(StudioEditorExit(id: "offer", dirty: changed, busy: busy, keyboard: field != nil) { field = nil })
        }
    }
}
