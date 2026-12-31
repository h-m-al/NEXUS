import Foundation
import SwiftUI

struct CoachDashboard: View {
    let studio: CoachingStudio

    var body: some View {
        let now = studio.now
        // CoachingStudio orders by start time, then ID. Filtering preserves that order.
        let rows = studio.sessions
        let completed = rows.filter { $0.status == .completed }
        let requests = rows.filter { $0.status == .requested && $0.proposal == nil && $0.start > now }
        let waiting = rows.filter { $0.proposal != nil && $0.start > now }
        let ending = rows.filter { $0.status == .confirmed && $0.end <= now }
        let next = rows.first { $0.status == .confirmed && $0.end > now }
        List {
            Section {
                StudioHeading(symbol: "calendar.badge.clock", eyebrow: "Faisal · Local studio",
                    title: StudioAgenda.title(requests: requests.count, ready: ending.count,
                                              waiting: waiting.count, scheduled: next != nil),
                    detail: "\(completed.count) completed · \(completed.reduce(0) { $0 + $1.minutes }) minutes coached on this device")
                    .padding(.vertical, 5)
            }.listRowBackground(NexusTheme.surface)
            if let earliest = requests.first {
                Section("Needs your response") {
                    Text("Nearest start: \(earliest.start.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote).foregroundStyle(.secondary)
                    sessionLinks(requests)
                }
            }
            if !ending.isEmpty {
                Section("Ready to complete") { sessionLinks(ending) }
            }
            if let next {
                Section(next.start <= now ? "In progress" : "Next session") { sessionLinks([next]) }
            }
            if !waiting.isEmpty { Section("Waiting for player") { sessionLinks(waiting) } }
            Section("Studio") {
                NavigationLink { CoachingCalendar(studio: studio) } label: { Label("Schedule and availability", systemImage: "calendar") }
                NavigationLink { CoachingMilestonesView(studio: studio) } label: { Label("Achievements", systemImage: "trophy") }
                NavigationLink { CoachPracticeView(personaID: studio.personaID) } label: { Label("Practice library", systemImage: "book") }
            }
            Section { Text("This demo manages Coach Faisal’s listing on this device.")
                    .font(.footnote).foregroundStyle(NexusTheme.secondary) }
        }
        // CoachingHubView owns initial load and foreground refresh for both roles.
        .coachingList().navigationTitle("Coach dashboard")
    }

    @ViewBuilder private func sessionLinks(_ sessions: [CoachingBooking]) -> some View {
        ForEach(sessions) { session in
            NavigationLink { CoachingSessionDetail(studio: studio, id: session.id) } label: {
                CoachingSessionRow(session: session, coachMode: true)
            }.accessibilityIdentifier("studio.session." + session.id)
        }
    }
}

struct CoachingProgressView: View {
    @State private var studio: CoachingStudio
    init(personaID: String) { _studio = State(initialValue: CoachingStudio(personaID: personaID, loadImmediately: false)) }
    var body: some View {
        Group {
            if let issue = studio.loadError {
                ContentUnavailableView { Label("Progress unavailable", systemImage: "trophy") }
                    description: { Text(issue) } actions: { Button("Try again") { studio.reload() } }
            } else if !studio.hasLoaded {
                ProgressView("Opening achievements")
            } else if studio.isCoach {
                CoachingMilestonesView(studio: studio)
            } else {
                ContentUnavailableView("Coach achievements", systemImage: "trophy", description: Text("The Coach demo earns milestones by completing its sessions."))
            }
        }
        .onAppear { studio.reload() }
    }
}

struct CoachingMilestonesView: View {
    let studio: CoachingStudio

    var body: some View {
        let badges = CoachingMilestone.progress(bookings: studio.sessions)
        List {
            Section {
                Text("\(badges.filter(\.earned).count) of \(badges.count) earned")
                    .font(.title2.bold()).foregroundStyle(NexusTheme.gold)
            }
            ForEach(badges) { badge in
                Section(badge.category) {
                    Label(badge.title, systemImage: badge.earned ? "checkmark.seal.fill" : badge.symbol)
                        .font(.headline).foregroundStyle(badge.earned ? NexusTheme.gold : NexusTheme.text)
                    Text(badge.detail)
                    ProgressView(value: Double(min(badge.current, badge.goal)), total: Double(badge.goal))
                        .accessibilityLabel(badge.title)
                        .accessibilityValue("\(min(badge.current, badge.goal)) of \(badge.goal)")
                    Text(badge.earned ? "Earned" : "\(badge.current) of \(badge.goal)").font(.caption).foregroundStyle(NexusTheme.secondary)
                }
            }
        }
        .coachingList().navigationTitle("Your coaching journey")
    }
}

private struct CoachingDecision {
    let booking: CoachingBooking
    let status: CoachingStatus
}

struct CoachingSessionDetail: View {
    let studio: CoachingStudio
    let id: String
    @State private var action: CoachingDecision?
    @State private var issue: String?
    @State private var celebration: String?
    @State private var practiceLibrary: CoachPracticeLibrary?
    @State private var choosingPlan = false
    @State private var reason = ""
    @State private var accepting: CoachingBooking?
    @State private var removingPlan: CoachingBooking?
    @Environment(\.nexusQuietMotion) private var quiet
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let session = studio.session(id), let listing = CoachingListing.fixtures.first(where: { $0.id == session.coachID }) {
                List {
                    Section {
                        NexusBadge(session.statusText(at: studio.now)).accessibilityIdentifier("booking.status")
                        Text(session.focus).font(.title3.bold()).accessibilityIdentifier("booking.detailFocus")
                        LabeledContent("Coach", value: listing.name)
                        LabeledContent("Player", value: session.playerName)
                    }
                    Section("Schedule") {
                        LabeledContent("Starts", value: session.start.formatted(date: .abbreviated, time: .shortened))
                        LabeledContent("Duration", value: "\(session.minutes) minutes")
                        Text(TimeZone.current.identifier).font(.subheadline).foregroundStyle(NexusTheme.secondary)
                        if let rate = listing.hourlyFils {
                            StudioPrice(hourly: rate, minutes: session.minutes, total: session.priceFils)
                        }
                        LabeledContent("Booking ID") { Text(session.id).textSelection(.enabled).font(.footnote.monospaced()) }
                            .accessibilityElement(children: .combine).accessibilityLabel("Booking ID")
                            .accessibilityValue(session.id).accessibilityIdentifier("booking.detailID")
                    }
                    if let reason = session.declineReason {
                        Section("Coach’s reason") { Text(reason) }
                    }
                    if let proposal = session.proposal, session.start > studio.now {
                        Section("Proposed time") {
                            Text(proposal.start, format: .dateTime.weekday().month().day().hour().minute()).font(.headline)
                            Text(proposal.reason)
                            if let rate = listing.hourlyFils, let price = listing.quote(minutes: proposal.minutes) {
                                StudioPrice(hourly: rate, minutes: proposal.minutes, total: price)
                            }
                            Text("The original session stays reserved until the player accepts.")
                            if studio.isPlayer && proposal.start > studio.now {
                                Button("Accept new time") { accepting = session }.buttonStyle(StudioAction())
                                    .accessibilityIdentifier("booking.proposal.accept")
                            }
                            Button(studio.isCoach ? "Withdraw proposal" : "Decline new time") {
                                do { try studio.closeProposal(session) } catch { issue = error.localizedDescription }
                            }.accessibilityIdentifier("booking.proposal.close")
                        }
                    }
                    Section("Practice plan") {
                        if let plan = session.practicePlan {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(plan.title).font(.headline)
                                Text(plan.game).font(.subheadline).foregroundStyle(NexusTheme.secondary)
                                Text(plan.objective).font(.subheadline)
                            }
                            .padding(.vertical, 2)
                            ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                                Text("\(index + 1). \(step)")
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Debrief").font(.caption.weight(.semibold)).foregroundStyle(NexusTheme.secondary)
                                Text(plan.debrief)
                            }
                        } else {
                            Text("No practice plan attached to this session.")
                                .foregroundStyle(NexusTheme.secondary)
                        }
                        if studio.isCoach && session.status == .confirmed && session.coachID == CoachingListing.studioID {
                            Button(session.practicePlan == nil ? "Attach practice plan" : "Replace practice plan") {
                                choosingPlan = true
                            }
                            if session.practicePlan != nil {
                                Button("Remove practice plan", role: .destructive) {
                                    removingPlan = session
                                }
                            }
                        }
                    }
                    if let celebration {
                        Section {
                            Label(celebration, systemImage: "trophy.fill").foregroundStyle(NexusTheme.gold)
                                .accessibilityAddTraits(.isHeader)
                        }
                    }
                    if session.status == .expired || (session.status == .requested && session.start <= studio.now) {
                        Section { Text("This request expired when its start time passed.") }
                    }
                    if (session.status == .requested || session.status == .confirmed), session.start > studio.now {
                        Section {
                            if session.status == .requested && studio.isCoach && session.proposal == nil {
                                Button("Accept request") { action = CoachingDecision(booking: session, status: .confirmed) }
                                    .buttonStyle(StudioAction()).accessibilityIdentifier("booking.accept")
                                DisclosureGroup("Decline request") {
                                    TextField("Reason for the player", text: $reason, axis: .vertical).lineLimit(2...5)
                                    Text("8–300 characters. Declining releases this opening.").font(.footnote)
                                    Button("Review decline", role: .destructive) { action = CoachingDecision(booking: session, status: .declined) }
                                        .disabled(!CoachingProposal.valid(reason.trimmingCharacters(in: .whitespacesAndNewlines)))
                                }
                            }
                            if session.proposal == nil {
                                NavigationLink {
                                    BookingEditor(studio: studio, listing: listing, original: session)
                                } label: {
                                    Label(studio.isCoach ? "Propose a new time" : "Reschedule", systemImage: "calendar.badge.clock")
                                        .foregroundStyle(NexusTheme.accent)
                                        .font(.body.weight(.semibold))
                                        .frame(minHeight: 44)
                                }
                                .accessibilityIdentifier("booking.reschedule")
                            }
                            if studio.isPlayer || session.status == .confirmed {
                                Button("Cancel session", role: .destructive) { action = CoachingDecision(booking: session, status: .cancelled) }
                            }
                        }
                    }
                    if session.status == .confirmed && session.end <= studio.now && studio.isCoach {
                        Section {
                            Button("Mark completed") { action = CoachingDecision(booking: session, status: .completed) }
                        } footer: {
                            Text("Completion adds this session’s minutes to your local coaching progress.")
                        }
                    }
                }
            } else {
                ContentUnavailableView("Session unavailable", systemImage: "calendar.badge.exclamationmark")
            }
        }
        .coachingList().navigationTitle("Session details").navigationBarTitleDisplayMode(.inline)
        .onAppear {
            studio.reload()
            if studio.isCoach {
                let library = practiceLibrary ?? CoachPracticeLibrary(personaID: studio.personaID)
                practiceLibrary = library
                library.refresh()
            }
        }
        .studioSheet(isPresented: $choosingPlan) {
            if let session = studio.session(id), let library = practiceLibrary {
                NavigationStack {
                    List {
                        if library.plans.isEmpty {
                            Text("No saved practice plans yet. Create one in the Practice library first.")
                                .foregroundStyle(NexusTheme.secondary)
                        } else {
                            ForEach(library.plans) { plan in
                                Button {
                                    assignPlan(plan, to: session)
                                    choosingPlan = false
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(plan.title).font(.headline)
                                        Text("\(plan.game) · \(plan.steps.count) drills")
                                            .font(.caption).foregroundStyle(NexusTheme.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .navigationTitle("Choose practice plan")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { choosingPlan = false }
                        }
                    }
                    .onAppear { library.refresh() }
                }
            }
        }

        .confirmationDialog("Remove the practice plan from this session?", isPresented: Binding(
            get: { removingPlan != nil }, set: { if !$0 { removingPlan = nil } }), presenting: removingPlan) { snapshot in
            Button("Remove plan", role: .destructive) { assignPlan(nil, to: snapshot) }
        }
        .confirmationDialog("Replace your reserved time?", isPresented: Binding(
            get: { accepting != nil }, set: { if !$0 { accepting = nil } }), titleVisibility: .visible, presenting: accepting) { snapshot in
            Button("Confirm new time") {
                guard let proposal = snapshot.proposal else { return }
                do {
                    try studio.reschedule(snapshot, to: CoachingStart(slotID: proposal.slotID, date: proposal.start), minutes: proposal.minutes)
                } catch { issue = error.localizedDescription }
            }
        } message: { snapshot in
            if let proposal = snapshot.proposal {
                Text("\(proposal.start.formatted(date: .abbreviated, time: .shortened)) · \(proposal.minutes) min. The original opening will be released.")
            }
        }
        .confirmationDialog("Update this local session?", isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } }),
                            titleVisibility: .visible, presenting: action) { selected in
            Button(selected.status == .declined ? "Decline request" : selected.status == .cancelled ? "Cancel session" : selected.status == .completed ? "Mark completed" : "Accept request",
                   role: selected.status == .cancelled || selected.status == .declined ? .destructive : nil) { apply(selected) }
                    .accessibilityIdentifier("booking.decision.confirm")
            Button("Keep current status", role: .cancel) {}
        } message: { selected in
            if selected.status == .declined { Text(reason + "\nThe player sees this reason. This time will be released.") }
            else if selected.status == .cancelled { Text("The session will be cancelled for both participants.") }
            else { Text(selected.booking.focus) }
        }
        .alert("Could not update session", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(issue ?? "") }
        .sensoryFeedback(.success, trigger: celebration)
    }

    private func apply(_ selected: CoachingDecision) {
        do {
            try studio.changeStatus(selected.booking, to: selected.status, reason: reason)
            guard selected.status == .completed else { return }
            let new = CoachingMilestone.unlocked(completing: selected.booking.id, bookings: studio.sessions)
            if !new.isEmpty {
                withAnimation(reduceMotion || quiet ? nil : .easeOut(duration: 0.25)) {
                    celebration = "Achievement earned · " + new.map(\.title).joined(separator: ", ")
                }
            }
        } catch { issue = error.localizedDescription }
    }

    private func assignPlan(_ plan: PracticePlan?, to booking: CoachingBooking) {
        do {
            try studio.assignPracticePlan(plan, to: booking)
        } catch {
            issue = error.localizedDescription
        }
    }

}
