import CryptoKit
import Foundation
import SwiftUI

@MainActor
struct ConnectedPracticeSessionDetails: View {
    let model: FirebaseWorkspaceModel
    let bookingID: String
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
                        Text(booking.focus).font(.headline)
                        LabeledContent("Status", value: booking.statusLabel(at: .now))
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
            .navigationTitle("Session details")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task(id: revision) {
                do {
                    let current = try await model.bookings.booking(id: bookingID)
                    try Task.checkCancellation()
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
            } else { Text("The player has not rated this session.").foregroundStyle(.secondary) }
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
    @State private var issue: String?

    private var service: FirebasePracticePlanService { FirebasePracticePlanService(account: account) }
    private var canEdit: Bool {
        account.identity?.userID == booking.coachUID && account.identity?.isCoach == true && booking.status == "confirmed"
    }

    var body: some View {
        Section("Practice plan") {
            if let plan = snapshot?.plan {
                Text(plan.title).font(.headline)
                Text(plan.game).foregroundStyle(.secondary)
                Text(plan.objective)
                ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                    Text("\(index + 1). \(step)")
                }
                LabeledContent("Debrief", value: plan.debrief)
            } else if loaded {
                Text("No practice plan attached.").foregroundStyle(.secondary)
            }
            if let issue { Text(issue).foregroundStyle(NexusTheme.danger) }
            if busy { ProgressView() }
            if canEdit, loaded, library != nil {
                Button(snapshot == nil ? "Attach practice plan" : "Replace practice plan") { choosing = true }
                if let snapshot {
                    Button("Remove practice plan", role: .destructive) {
                        Task {
                            await change {
                                try await service.remove(bookingID: booking.id, version: snapshot.version)
                                return nil
                            }
                        }
                    }
                }
            }
        }
        .disabled(busy)
        .task(id: booking.id + "/" + booking.status + "/" + (account.identity?.userID ?? "")) {
            snapshot = nil
            library = nil
            await reload()
        }
        .sheet(isPresented: $choosing) {
            if let library {
                NavigationStack {
                    List {
                        Section("My plans") {
                            if let error = library.loadError {
                                Text(error).foregroundStyle(NexusTheme.danger)
                                Button("Try again", action: library.refresh)
                            } else if library.plans.isEmpty {
                                Text("No saved plans yet. Choose a sample drill below or create one in your practice library.").foregroundStyle(.secondary)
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
                                        Text(plan.game).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        Section("Sample drills") {
                            ForEach(PracticePlan.samples) { sample in
                                Button {
                                    choosing = false
                                    let data = ConnectedPracticePlan(title: sample.title, game: sample.game,
                                        objective: sample.objective, steps: sample.steps, debrief: sample.debrief)
                                    let version = snapshot?.version
                                    Task { await change { try await service.save(data, bookingID: booking.id, replacing: version) } }
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text(sample.title)
                                        Text("\(sample.game) · Sample drill").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        NavigationLink("Practice library") { CoachPracticeView(library: library) }
                    }
                    .coachingList()
                    .onAppear(perform: library.refresh)
                    .navigationTitle("Choose a plan")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { choosing = false } } }
                }
            } else {
                NavigationStack {
                    ContentUnavailableView("Practice library unavailable", systemImage: "book.closed")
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
            if canEdit, let uid = account.identity?.userID {
                let key = Data((account.configuration.firestoreURL.absoluteString + "/" + uid).utf8)
                let digest = SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
                let file = try NexusFiles.url("coach-practice-" + digest + ".json")
                library = CoachPracticeLibrary(personaID: "coach", fileURL: file)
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
