import Foundation
import SwiftUI

struct CoachDashboard: View {
    let studio: CoachingStudio

    var body: some View {
        let rows = studio.sessions
        let completed = rows.filter { $0.status == .completed }
        let requests = rows.filter { $0.status == .requested && $0.start > studio.now }
        let earliestRequest = requests.min(by: { $0.start < $1.start })
        let ending = rows.filter { $0.status == .confirmed && $0.end <= studio.now }
        let next = rows.first { $0.status == .confirmed && $0.end > studio.now }
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("COACH FAISAL · ORBITCOACH").font(.caption.weight(.semibold)).foregroundStyle(NexusTheme.accent)
                    Text("\(completed.count) completed").font(.title.weight(.semibold)).foregroundStyle(NexusTheme.gold)
                    Text("\(completed.reduce(0) { $0 + $1.minutes }) minutes coached on this device")
                        .foregroundStyle(.secondary)

                    Divider()
                        .padding(.vertical, 2)

                    if let earliest = earliestRequest {
                        Text(requests.count == 1 ? "1 pending request" : "\(requests.count) pending requests")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(NexusTheme.text)
                        Text("Nearest start: \(earliest.start.formatted(date: .abbreviated, time: .shortened))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("No pending requests")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }
            if !requests.isEmpty {
                Section("Needs your response") { sessionLinks(requests) }
            }
            if let next {
                Section("Next session") { sessionLinks([next]) }
            }
            if !ending.isEmpty {
                Section("Ready to complete") { sessionLinks(ending) }
            }
            Section("Studio") {
                NavigationLink { CoachingCalendar(studio: studio) } label: { Label("Schedule and availability", systemImage: "calendar") }
                NavigationLink { CoachingMilestonesView(studio: studio) } label: { Label("Achievements", systemImage: "trophy") }
                NavigationLink { CoachPracticeView(personaID: studio.personaID) } label: { Label("Practice library", systemImage: "book") }
            }
            Section { Text("The Coach demo manages Faisal’s listing. All requests, rates and activity are local to this device.")
                    .font(.footnote).foregroundStyle(.secondary) }
        }
        .coachingList().navigationTitle("Coach dashboard")
        .onAppear { studio.reload() }
    }

    @ViewBuilder private func sessionLinks(_ sessions: [CoachingBooking]) -> some View {
        ForEach(sessions) { session in
            NavigationLink { CoachingSessionDetail(studio: studio, id: session.id) } label: {
                CoachingSessionRow(session: session, coachMode: true)
            }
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
                    Text(badge.earned ? "Earned" : "\(badge.current) of \(badge.goal)").font(.caption).foregroundStyle(.secondary)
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
    @State private var practiceLibrary: CoachPracticeLibrary
    @State private var choosingPlan = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(studio: CoachingStudio, id: String) {
        self.studio = studio
        self.id = id
        _practiceLibrary = State(initialValue: CoachPracticeLibrary(personaID: studio.personaID))
    }

    var body: some View {
        Group {
            if let session = studio.session(id), let listing = CoachingListing.fixtures.first(where: { $0.id == session.coachID }) {
                List {
                    Section {
                        NexusBadge(session.statusText(at: studio.now))
                        Text(session.focus).font(.title3.bold())
                        LabeledContent("Coach", value: listing.name)
                        LabeledContent("Player", value: session.playerName)
                    }
                    Section("Schedule") {
                        LabeledContent("Starts", value: session.start.formatted(date: .abbreviated, time: .shortened))
                        LabeledContent("Duration", value: "\(session.minutes) minutes")
                        LabeledContent("Demo price", value: CoachingListing.amount(session.priceFils))
                    }
                    Section("Practice plan") {
                        if let plan = session.practicePlan {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(plan.title).font(.headline)
                                Text(plan.game).font(.subheadline).foregroundStyle(.secondary)
                                Text(plan.objective).font(.subheadline)
                            }
                            .padding(.vertical, 2)
                            ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                                Text("\(index + 1). \(step)")
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Debrief").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Text(plan.debrief)
                            }
                        } else {
                            Text("No practice plan attached to this session.")
                                .foregroundStyle(.secondary)
                        }
                        if studio.isCoach && session.status == .confirmed && session.coachID == CoachingListing.studioID {
                            Button(session.practicePlan == nil ? "Attach practice plan" : "Replace practice plan") {
                                practiceLibrary.refresh()
                                choosingPlan = true
                            }
                            if session.practicePlan != nil {
                                Button("Remove practice plan", role: .destructive) {
                                    assignPlan(nil, to: session)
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
                            if session.status == .requested && studio.isCoach {
                                Button("Accept request") { action = CoachingDecision(booking: session, status: .confirmed) }
                            }
                            NavigationLink("Reschedule") { BookingEditor(studio: studio, listing: listing, original: session) }
                            Button("Cancel session", role: .destructive) { action = CoachingDecision(booking: session, status: .cancelled) }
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
                practiceLibrary.refresh()
            }
        }
        .sheet(isPresented: $choosingPlan) {
            PracticePlanPickerSheet(library: practiceLibrary, hasSession: studio.session(id) != nil) { selected in
                choosingPlan = false
                if let session = studio.session(id) {
                    assignPlan(selected, to: session)
                }
            }
        }

        .confirmationDialog("Update this local session?", isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } }),
                            titleVisibility: .visible, presenting: action) { selected in
            Button(selected.status == .cancelled ? "Cancel session" : selected.status == .completed ? "Mark completed" : "Accept request",
                   role: selected.status == .cancelled ? .destructive : nil) { apply(selected) }
            Button("Keep current status", role: .cancel) {}
        }
        .alert("Could not update session", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(issue ?? "") }
        .sensoryFeedback(.success, trigger: celebration)
    }

    private func apply(_ selected: CoachingDecision) {
        do {
            try studio.changeStatus(selected.booking, to: selected.status)
            guard selected.status == .completed else { return }
            let new = CoachingMilestone.unlocked(completing: selected.booking.id, bookings: studio.sessions)
            if !new.isEmpty {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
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

private struct PracticePlanPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let library: CoachPracticeLibrary
    let hasSession: Bool
    let onSelect: (PracticePlan) -> Void
    @State private var creatingPlan: PracticePlan?

    var body: some View {
        NavigationStack {
            Group {
                if !hasSession {
                    ContentUnavailableView("Session unavailable", systemImage: "calendar.badge.exclamationmark")
                } else {
                    List {
                        Section("My plans") {
                            if let loadError = library.loadError {
                                Text(loadError).foregroundStyle(NexusTheme.danger)
                                Button("Try loading again", action: library.refresh)
                            } else if !library.loaded {
                                ProgressView("Opening practice plans")
                            } else if library.plans.isEmpty {
                                Text("No saved practice plans yet. Choose a sample drill below or create a new plan.")
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(library.plans) { plan in
                                    Button {
                                        onSelect(plan)
                                    } label: {
                                        planRow(plan, subtitle: "\(plan.game) · \(drillCount(plan.steps.count))")
                                    }
                                }
                            }
                        }
                        Section("Sample drills") {
                            ForEach(PracticePlan.samples) { sample in
                                Button {
                                    onSelect(sample.sessionSnapshot())
                                } label: {
                                    planRow(sample, subtitle: "\(sample.game) · \(drillCount(sample.steps.count)) · Sample drill")
                                }
                            }
                        }
                        Section("Manage library") {
                            Button("New practice plan", systemImage: "plus") {
                                creatingPlan = .new()
                            }
                            .disabled(!library.loaded || library.loadError != nil)
                            NavigationLink {
                                CoachPracticeView(library: library)
                            } label: {
                                Label("Open practice library", systemImage: "book")
                            }
                        }
                    }
                    .coachingList()
                }
            }
            .navigationTitle("Choose practice plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                if hasSession {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("New plan", systemImage: "plus") { creatingPlan = .new() }
                            .disabled(!library.loaded || library.loadError != nil)
                    }
                }
            }
            .onAppear(perform: library.refresh)
            .sheet(item: $creatingPlan) { draft in
                PracticePlanEditor(library: library, initial: draft, original: nil)
            }
        }
    }

    private func planRow(_ plan: PracticePlan, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(plan.title).font(.headline)
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func drillCount(_ count: Int) -> String {
        count == 1 ? "1 drill" : "\(count) drills"
    }
}
