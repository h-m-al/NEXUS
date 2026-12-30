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
    @State private var changingPlan = false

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
                    ConnectedPracticePlanSection(account: model.account, booking: booking, changing: $changingPlan)
                    if booking.status == "completed" {
                        SessionFeedbackSection(service: model.bookings, booking: booking) { self.booking = $0 }
                    }
                } else if let issue {
                    Text(issue).foregroundStyle(NexusTheme.danger)
                } else {
                    ProgressView("Loading session")
                }
                Button("Refresh details") {
                    booking = nil
                    issue = nil
                    revision = UUID()
                }.disabled(changingPlan || (booking == nil && issue == nil))
            }
            .scrollDismissesKeyboard(.interactively)
            .coachingList()
            .interactiveDismissDisabled(changingPlan)
            .navigationTitle("Session details")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(changingPlan) }
            }
            .task(id: revision) {
                do {
                    let current = try await model.bookings.booking(id: bookingID)
                    try Task.checkCancellation()
                    guard let uid = model.account.identity?.userID, current.counterpart(for: uid) != nil else {
                        throw BookingServiceIssue.denied
                    }
                    booking = current
                } catch {
                    guard !Task.isCancelled else { return }
                    if error as? IdentityIssue == .signInAgain { model.endSession() }
                    else { issue = error.localizedDescription }
                }
            }
        }
    }
}

@MainActor
private struct SessionFeedbackSection: View {
    let service: FirebaseBookingService
    let booking: ConnectedBooking
    let saved: (ConnectedBooking) -> Void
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
                        do { saved(try await service.rate(booking, stars: stars, feedback: note)) }
                        catch { issue = error.localizedDescription }
                        busy = false
                    }
                }.disabled(stars == 0 || note.unicodeScalars.count > 300)
                if let issue { Text(issue).foregroundStyle(NexusTheme.danger) }
            } else { Text("The player has not rated this session.").foregroundStyle(NexusTheme.secondary) }
        } header: { Text("Player feedback") } footer: {
            if booking.rating == nil && service.account.identity?.userID == booking.playerUID {
                Text("Your stars contribute to your coach’s public rating. Your written feedback is visible only to you and the coach.")
            }
        }
        .disabled(busy)
    }
}

@MainActor
private struct ConnectedPracticePlanSection: View {
    let account: FirebaseIdentityService
    let booking: ConnectedBooking
    @Binding var changing: Bool
    @State private var snapshot: SessionPracticeSnapshot?
    @State private var library: CoachPracticeLibrary?
    @State private var loaded = false
    @State private var busy = false
    @State private var choosing = false
    @State private var removing: SessionPracticeSnapshot?
    @State private var issue: String?

    private var service: FirebasePracticePlanService { FirebasePracticePlanService(account: account) }
    private var canEdit: Bool {
        account.identity?.userID == booking.coachUID && account.identity?.isCoach == true && booking.status == "confirmed"
    }

    var body: some View {
        Section("Practice plan") {
            if let plan = snapshot?.plan {
                StudioHeading(symbol: "list.number", eyebrow: plan.game, title: plan.title, detail: plan.objective)
                ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                    Text("\(index + 1). \(step)")
                }
                LabeledContent("Debrief", value: plan.debrief)
            } else if loaded {
                Text("No practice plan attached.").foregroundStyle(NexusTheme.secondary)
            }
            if let issue { Text(issue).foregroundStyle(NexusTheme.danger) }
            if busy { ProgressView("Checking practice plan") }
            if !loaded && !busy && issue != nil { Button("Retry practice plan") { Task { await reload() } } }
            if canEdit, loaded, library != nil {
                Button(snapshot == nil ? "Attach practice plan" : "Replace practice plan") { choosing = true }
                    .accessibilityIdentifier("booking.plan.attach")
                if let snapshot {
                    Button("Remove practice plan", role: .destructive) { removing = snapshot }
                        .accessibilityIdentifier("booking.plan.remove")
                }
            }
        }
        .disabled(busy)
        .confirmationDialog("Remove the plan for both participants?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { old in
            Button("Remove practice plan", role: .destructive) {
                Task {
                    await change {
                        try await service.remove(bookingID: booking.id, version: old.version)
                        return nil
                    }
                }
            }
            Button("Keep plan", role: .cancel) {}
        } message: { old in Text(old.plan.title + " will stay in your personal library if you saved a copy.") }
        .task(id: booking.id + "/" + booking.status + "/" + (account.identity?.userID ?? "")) {
            snapshot = nil
            library = nil
            await reload()
        }
        .studioSheet(isPresented: $choosing) {
            if let library {
                NavigationStack {
                    List {
                        Section("My plans") {
                            if let error = library.loadError {
                                Text(error).foregroundStyle(NexusTheme.danger)
                                Button("Try again", action: library.refresh)
                            } else if library.plans.isEmpty {
                                Text("Create a plan or adapt a sample in your practice library.").foregroundStyle(NexusTheme.secondary)
                            }
                            ForEach(library.plans) { plan in
                                Button {
                                    choosing = false
                                    let data = ConnectedPracticePlan(title: plan.title, game: plan.game,
                                        objective: plan.objective, steps: plan.steps, debrief: plan.debrief)
                                    let version = snapshot?.version
                                    Task { await change { try await service.save(data, bookingID: booking.id, replacing: version) } }
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text(plan.title)
                                        Text(plan.game).font(.caption).foregroundStyle(NexusTheme.secondary)
                                    }
                                }
                            }
                        }
                        NavigationLink("Practice library") { CoachPracticeView(library: library) }
                    }
                    .coachingList().onAppear(perform: library.refresh)
                    .navigationTitle("Choose a plan")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { choosing = false } } }
                }
            }
        }
    }

    private func reload() async {
        guard !busy else { return }
        loaded = false
        busy = true
        issue = nil
        defer { busy = false }
        do {
            let result = try await service.load(bookingID: booking.id)
            try Task.checkCancellation()
            if canEdit {
                library = try ConnectedCoachLibrary.make(for: account)
            }
            snapshot = result
            loaded = true
        } catch is CancellationError {} catch { issue = error.localizedDescription }
    }

    private func change(_ action: () async throws -> SessionPracticeSnapshot?) async {
        guard loaded, !busy else { return }
        busy = true
        changing = true
        issue = nil
        defer {
            busy = false
            changing = false
        }
        do { snapshot = try await action() }
        catch {
            loaded = false
            issue = error.localizedDescription
        }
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
