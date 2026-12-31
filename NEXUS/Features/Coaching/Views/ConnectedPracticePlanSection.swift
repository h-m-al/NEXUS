import CryptoKit
import Foundation
import SwiftUI

@MainActor
struct ConnectedPracticeSessionDetails: View {
    let model: FirebaseWorkspaceModel
    let bookingID: String
    let listing: FirebaseBookingService.Coach?
    @Environment(\.dismiss) private var dismiss
    @State private var booking: ConnectedBooking?
    @State private var issue: String?
    @State private var revision = UUID()
    @Environment(\.scenePhase) private var phase
    @State private var snapshot: SessionPracticeSnapshot?
    @State private var planLoaded = false
    @State private var readingPlan = false
    @State private var changingPlan = false
    @State private var removing: SessionPracticeSnapshot?
    @State private var planIssue: String?
    @State private var choice: PlanChoice?

    private var account: FirebaseIdentityService { model.account }
    private var service: FirebasePracticePlanService { FirebasePracticePlanService(account: account) }

    private func canEdit(_ current: ConnectedBooking) -> Bool {
        current.id == bookingID && account.identity?.userID == current.coachUID &&
            account.identity?.isCoach == true && current.status == "confirmed"
    }

    private var watchedBooking: String? {
        guard let booking, phase == .active, planLoaded, !readingPlan, !changingPlan,
              account.identity?.userID == booking.playerUID, booking.status == "confirmed" else { return nil }
        return booking.id
    }

    var body: some View {
        NavigationStack {
            List {
                if let booking {
                    Section {
                        StudioHeading(symbol: "calendar.badge.clock", eyebrow: booking.statusLabel(at: .now),
                            title: booking.focus, detail: booking.start.formatted(date: .abbreviated, time: .shortened) + " · " + TimeZone.current.identifier)
                        BookingParticipantLine(service: model.bookings, booking: booking, listing: listing, revision: revision)
                        LabeledContent("Duration", value: "\(booking.minutes) minutes")
                        if let rate = booking.hourlyFils, let price = booking.priceFils {
                            StudioPrice(hourly: rate, minutes: booking.minutes, total: price)
                        } else { Text("This older session has no quoted price.").font(.footnote) }
                        if let reason = booking.declineReason { LabeledContent("Coach’s reason", value: reason) }
                        LabeledContent("Booking ID") {
                            Text(booking.id).font(.footnote.monospaced()).textSelection(.enabled)
                        }
                    }
                    practiceSection(booking)
                    if booking.status == "completed" {
                        SessionFeedbackSection(service: model.bookings, booking: booking) { self.booking = $0 }
                    }
                } else if let issue {
                    Text(issue).foregroundStyle(NexusTheme.danger)
                } else {
                    ProgressView("Loading session")
                }
                Button("Refresh details") {
                    snapshot = nil
                    planLoaded = false
                    planIssue = nil
                    booking = nil
                    issue = nil
                    revision = UUID()
                }.disabled(changingPlan || readingPlan || choice != nil || (booking == nil && issue == nil))
            }
            .scrollDismissesKeyboard(.interactively)
            .coachingList()
            .navigationDestination(item: $choice) { selection in
                chooser(selection)
            }
            .navigationTitle("Session details")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .disabled(changingPlan || choice != nil)
                        .accessibilityIdentifier("booking.session.done")
                }
            }
        }
        .interactiveDismissDisabled(changingPlan || choice != nil)
        .task(id: revision) {
            if booking != nil {
                if !planLoaded && planIssue == nil { await reloadPlan() }
                return
            }
            do {
                let current = try await model.bookings.booking(id: bookingID)
                try Task.checkCancellation()
                guard let uid = model.account.identity?.userID, current.counterpart(for: uid) != nil else {
                    throw BookingServiceIssue.denied
                }
                booking = current
                await reloadPlan()
            } catch {
                guard !Task.isCancelled else { return }
                if error as? IdentityIssue == .signInAgain { model.endSession() }
                else { issue = error.localizedDescription }
            }
        }
        .task(id: watchedBooking) {
            guard let id = watchedBooking else { return }
            // Only the player follows changes. Never overwrite a coach's
            // selection or use a newer revision to submit an unreviewed edit.
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(10))
                    guard watchedBooking == id else { return }
                    let latest = try await service.load(bookingID: id)
                    try Task.checkCancellation()
                    guard watchedBooking == id else { return }
                    if snapshot != latest { snapshot = latest }
                } catch is CancellationError { return }
                catch {
                    guard !Task.isCancelled, watchedBooking == id else { return }
                    snapshot = nil
                    planLoaded = false
                    planIssue = error.localizedDescription
                    return
                }
            }
        }
    }

    private func practiceSection(_ booking: ConnectedBooking) -> some View {
        Section("Practice plan") {
            if let plan = snapshot?.plan {
                StudioHeading(symbol: "list.number", eyebrow: plan.game, title: plan.title, detail: plan.objective)
                ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                    Text("\(index + 1). \(step)")
                }
                LabeledContent("Debrief", value: plan.debrief)
                    .accessibilityIdentifier("booking.plan.debrief")
            } else if planLoaded {
                Text("No practice plan attached.").foregroundStyle(NexusTheme.secondary)
            }
            if let planIssue { Text(planIssue).foregroundStyle(NexusTheme.danger) }
            if readingPlan || changingPlan { ProgressView("Checking practice plan") }
            if !planLoaded && !readingPlan && planIssue != nil {
                Button("Retry practice plan") { Task { await reloadPlan() } }
            }
            if canEdit(booking), planLoaded {
                Button(snapshot == nil ? "Attach practice plan" : "Replace practice plan") {
                    guard choice == nil, removing == nil, canEdit(booking) else { return }
                    do {
                        choice = PlanChoice(id: booking.id, coach: booking.coachUID,
                                            version: snapshot?.version, library: try ConnectedCoachLibrary.make(for: account))
                    } catch { planIssue = error.localizedDescription }
                }
                .accessibilityIdentifier("booking.plan.attach")
                if let snapshot {
                    Button("Remove practice plan", role: .destructive) { removing = snapshot }
                        .accessibilityIdentifier("booking.plan.remove")
                }
            }
        }
        .disabled(readingPlan || changingPlan)
        .confirmationDialog("Remove the plan for both participants?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { old in
            Button("Remove practice plan", role: .destructive) {
                changePlan(replacing: old.version) {
                    try await service.remove(bookingID: bookingID, version: old.version)
                    return nil
                }
            }
            Button("Keep plan", role: .cancel) {}
        } message: { old in Text(old.plan.title + " will stay in your personal library if you saved a copy.") }
    }

    // The session owns this navigation destination. Never present a second
    // sheet from a lazy list section, or clear the library on row reappearance.
    private func chooser(_ selection: PlanChoice) -> some View {
        let library = selection.library
        return List {
            Section("My plans") {
                if let error = library.loadError {
                    Text(error).foregroundStyle(NexusTheme.danger)
                    Button("Try again", action: library.refresh)
                } else if library.plans.isEmpty {
                    Text("Create a plan or adapt a sample in your practice library.").foregroundStyle(NexusTheme.secondary)
                }
                ForEach(library.plans) { plan in
                    Button {
                        let data = ConnectedPracticePlan(title: plan.title, game: plan.game,
                            objective: plan.objective, steps: plan.steps, debrief: plan.debrief)
                        guard choice == selection, selection.id == bookingID,
                              selection.coach == account.identity?.userID else { return }
                        choice = nil
                        changePlan(replacing: selection.version) {
                            try await service.save(data, bookingID: selection.id, replacing: selection.version)
                        }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(plan.title)
                            Text(plan.game).font(.caption).foregroundStyle(NexusTheme.secondary)
                        }
                    }
                    .accessibilityIdentifier("booking.plan.choose." + plan.id)
                }
            }
            NavigationLink("Practice library") { CoachPracticeView(library: library, inSession: true) }
                .accessibilityIdentifier("booking.plan.library")
        }
        .coachingList().onAppear(perform: library.refresh)
        .navigationTitle("Choose a plan")
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { choice = nil }.accessibilityIdentifier("booking.plan.cancel")
            }
        }
    }

    private func reloadPlan() async {
        guard !readingPlan, !changingPlan, choice == nil, let booking,
              let uid = account.identity?.userID, booking.counterpart(for: uid) != nil else { return }
        readingPlan = true
        planIssue = nil
        defer { readingPlan = false }
        do {
            let result = try await service.load(bookingID: booking.id)
            try Task.checkCancellation()
            guard account.identity?.userID == uid, self.booking?.id == booking.id else { return }
            snapshot = result
            planLoaded = true
        } catch is CancellationError { }
        catch { planIssue = error.localizedDescription }
    }

    private func changePlan(replacing version: String?,
                            _ action: @escaping @MainActor () async throws -> SessionPracticeSnapshot?) {
        guard let booking, canEdit(booking), planLoaded, !readingPlan, !changingPlan else { return }
        guard version == snapshot?.version else {
            planIssue = SessionPracticeIssue.changed.localizedDescription
            planLoaded = false
            return
        }
        changingPlan = true
        planIssue = nil
        Task {
            defer { changingPlan = false }
            guard canEdit(booking) else { return }
            do {
                let result = try await action()
                guard canEdit(booking), self.booking?.id == booking.id else { return }
                snapshot = result
            } catch {
                planLoaded = false
                planIssue = error.localizedDescription
            }
        }
    }
}

/// Hold the original account-scoped library and write precondition while
/// the coach edits. Library changes must not change the navigation identity.
nonisolated private struct PlanChoice: Hashable {
    let id: String
    let coach: String
    let version: String?
    let library: CoachPracticeLibrary

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.coach == rhs.coach && lhs.version == rhs.version
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(coach)
        hasher.combine(version)
    }
}

@MainActor
private struct SessionFeedbackSection: View {
    let service: FirebaseBookingService
    let booking: ConnectedBooking
    let saved: (ConnectedBooking) -> Void
    @State private var progressNotice: String?
    @State private var stars = 0
    @State private var note = ""
    @State private var busy = false
    @State private var issue: String?

    var body: some View {
        Section {
            if let rating = booking.rating {
                Label("\(rating) / 5 stars", systemImage: "star.fill")
                if let feedback = booking.feedback, !feedback.isEmpty { Text(feedback) }
            } else if service.account.identity?.userID == booking.playerUID {
                Picker("Rating", selection: $stars) {
                    Text("Choose").tag(0)
                    ForEach(1...5, id: \.self) { Text("\($0)").tag($0) }
                }
                TextField("Private feedback for your coach (optional)", text: $note, axis: .vertical)
                Button("Submit rating") {
                    busy = true
                    Task {
                        do {
                            let result = try await service.rate(booking, stars: stars, feedback: note)
                            guard service.account.identity?.userID == result.playerUID else { busy = false; return }
                            saved(result)
                            await refreshAchievements()
                        }
                        catch { issue = error.localizedDescription }
                        busy = false
                    }
                }.disabled(stars == 0 || note.unicodeScalars.count > 300)
                if let issue { Text(issue).foregroundStyle(NexusTheme.danger) }
            } else { Text("The player has not rated this session.").foregroundStyle(NexusTheme.secondary) }
            if !service.account.configuration.isEmulator, booking.status == "completed" {
                Button("Refresh achievements") {
                    busy = true
                    Task { await refreshAchievements(); busy = false }
                }
                if let progressNotice { Text(progressNotice).font(.footnote).foregroundStyle(NexusTheme.secondary) }
            }
        } header: { Text("Player feedback") } footer: {
            if booking.rating == nil && service.account.identity?.userID == booking.playerUID {
                Text("Your stars contribute to your coach’s public rating. Your written feedback is visible only to you and the coach.")
            }
        }
        .disabled(busy)
    }

    private func refreshAchievements() async {
        guard !service.account.configuration.isEmulator, let actor = service.account.identity,
              [booking.playerUID, booking.coachUID].contains(actor.userID) else { return }
        let updated = try? await service.account.synchronize(.booking, reference: booking.id)
        guard service.account.identity == actor, !Task.isCancelled else { return }
        progressNotice = updated == true ? "Achievements are up to date." : "Update pending. Try again later."
    }
}

/// The private library uses the same account namespace whether opened from the
/// Studio or an individual receipt. A different service or user gets a fresh file.
@MainActor
struct ConnectedCoachLibrary: View {
    let account: FirebaseIdentityService
    @State private var library: CoachPracticeLibrary?
    @State private var issue: String?

    static func make(for account: FirebaseIdentityService) throws -> CoachPracticeLibrary {
        guard let actor = account.identity, actor.isCoach else { throw PracticeIssue.access }
        return CoachPracticeLibrary(personaID: "coach", fileURL: try storageURL(configuration: account.configuration, uid: actor.userID))
    }

    static func storageURL(configuration: FirebaseConfiguration, uid: String) throws -> URL {
        let key = Data((configuration.firestoreURL.absoluteString + "/" + uid).utf8)
        let digest = SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
        return try NexusFiles.url("coach-practice-" + digest + ".json")
    }

    var body: some View {
        Group {
            if let library { CoachPracticeView(library: library) }
            else if let issue {
                ContentUnavailableView { Label("Library unavailable", systemImage: "book.closed") }
                    description: { Text(issue) } actions: { Button("Retry", action: open) }
            } else { ProgressView("Opening your library") }
        }
        .onAppear(perform: open)
    }

    private func open() {
        do { library = try Self.make(for: account); issue = nil }
        catch { library = nil; issue = error.localizedDescription }
    }
}
