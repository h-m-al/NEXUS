import Foundation
import SwiftUI

struct CoachPracticeView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var library: CoachPracticeLibrary
    @State private var creating: PracticePlan?

    init(personaID: String) {
        _library = State(initialValue: CoachPracticeLibrary(personaID: personaID))
    }

    init(library: CoachPracticeLibrary) {
        _library = State(initialValue: library)
    }

    var body: some View {
        Group {
            if library.personaID == "coach" {
                List {
                    Section("My plans") {
                        if let issue = library.loadError {
                            Text(issue).foregroundStyle(NexusTheme.danger)
                            Button("Try loading again", action: library.refresh)
                        } else if !library.loaded {
                            ProgressView("Opening practice plans")
                        } else if library.plans.isEmpty {
                            Text("Create a plan or adapt a sample below for your next coaching session.")
                                .foregroundStyle(NexusTheme.secondary)
                        } else {
                            ForEach(library.plans) { plan in
                                NavigationLink {
                                    PracticePlanDetail(library: library, source: plan, template: false)
                                } label: { planLabel(plan) }
                                .accessibilityIdentifier("practice.plan." + plan.id)
                            }
                        }
                    }
                    Section("Sample drills") {
                        ForEach(PracticePlan.samples) { plan in
                            NavigationLink {
                                PracticePlanDetail(library: library, source: plan, template: true)
                            } label: { planLabel(plan) }
                        }
                    }
                }
                .coachingList()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("New plan", systemImage: "plus") { creating = .new() }
                            .accessibilityIdentifier("practice.new")
                            .disabled(!library.loaded || library.loadError != nil)
                    }
                }
                .onAppear(perform: library.refresh)
                .onChange(of: scenePhase) { _, phase in if phase == .active { library.refresh() } }
            } else {
                ContentUnavailableView("Coach practice library", systemImage: "lock",
                                       description: Text(PracticeIssue.access.localizedDescription))
            }
        }
        .navigationTitle("Practice library")
        .studioSheet(item: $creating) { draft in
            PracticePlanEditor(library: library, initial: draft, original: nil)
        }
    }

    private func planLabel(_ plan: PracticePlan) -> some View {
        StudioCaseRow(symbol: "list.number", title: plan.title, context: plan.objective,
                      status: plan.game + " · \(plan.steps.count) drills")
    }
}

private struct PracticePlanDetail: View {
    @Environment(\.dismiss) private var dismiss
    let library: CoachPracticeLibrary
    let source: PracticePlan
    let template: Bool
    @State private var editor: PracticePlan?
    @State private var deleting: PracticePlan?
    @State private var issue: String?
    @State private var savedCopy: String?

    var body: some View {
        let plan = template ? source : library.plans.first { $0.id == source.id }
        Group {
            if !template, let error = library.loadError {
                ContentUnavailableView { Label("Practice library unavailable", systemImage: "book.closed") }
                    description: { Text(error) } actions: { Button("Try again", action: library.refresh) }
            } else if let plan {
                List {
                    Section {
                        StudioHeading(symbol: "gamecontroller", eyebrow: plan.game, title: plan.title,
                                      detail: template ? "Sample · Adapt before using" : "Saved on this device")
                    }
                    Section("Learning objective") { Text(plan.objective) }
                    Section("Run the drill") {
                        ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                            Label { Text(step) } icon: {
                                Text(String(index + 1)).monospacedDigit().foregroundStyle(NexusTheme.accent)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Step \(index + 1). \(step)")
                        }
                    }
                    Section("Ask the player") { Text(plan.debrief) }
                    Section {
                        Button(template ? "Use as template" : "Edit plan", systemImage: template ? "doc.on.doc" : "pencil") {
                            savedCopy = nil
                            editor = template ? .new(from: plan) : plan
                        }
                        .disabled(library.loadError != nil)
                        if let savedCopy { Label("Saved to My plans · " + savedCopy, systemImage: "checkmark") }
                        if !template {
                            Button("Delete plan", role: .destructive) { deleting = plan }
                        }
                    }
                }
                .coachingList()
            } else {
                ContentUnavailableView("Plan unavailable", systemImage: "book.closed",
                                       description: Text("This plan may have been removed in another window."))
            }
        }
        .navigationTitle(template ? "Sample drill" : "Practice plan")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: library.refresh)
        .studioSheet(item: $editor) { initial in
            PracticePlanEditor(library: library, initial: initial, original: template ? nil : initial) { title in
                if template { savedCopy = title }
            }
        }
        .confirmationDialog("Delete this practice plan?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { original in
            Button("Delete plan", role: .destructive) {
                do { try library.remove(original); dismiss() } catch { issue = error.localizedDescription }
            }
            Button("Keep plan", role: .cancel) {}
        } message: { original in Text(original.title) }
        .alert("Could not delete plan", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(issue ?? "") }
    }
}

private struct PracticePlanEditor: View {
    @Environment(\.dismiss) private var dismiss
    let library: CoachPracticeLibrary
    let initial: PracticePlan
    let original: PracticePlan?
    let didSave: (String) -> Void
    @State private var draft: PracticePlan
    @State private var issue: String?
    @State private var changedElsewhere = false
    @State private var discarding = false

    init(library: CoachPracticeLibrary, initial: PracticePlan, original: PracticePlan?,
         didSave: @escaping (String) -> Void = { _ in }) {
        self.library = library
        self.initial = initial
        self.original = original
        self.didSave = didSave
        _draft = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Plan details") {
                    TextField("Plan title", text: $draft.title)
                    TextField("Game", text: $draft.game)
                }
                Section("Learning objective") {
                    TextField("What should the player learn?", text: $draft.objective, axis: .vertical).lineLimit(2...5)
                }
                Section {
                    TextField("Steps", text: Binding(get: { draft.steps.joined(separator: "\n") },
                                                     set: { draft.steps = $0.components(separatedBy: "\n") }), axis: .vertical)
                        .lineLimit(3...12)
                } header: { Text("Run the drill") } footer: { Text("Write one step per line. Include up to 12 steps.") }
                Section("Ask the player") {
                    TextField("Debrief question", text: $draft.debrief, axis: .vertical).lineLimit(2...5)
                }
            }
            .nexusReadingColumn(maximum: 620).scrollDismissesKeyboard(.interactively)
            .navigationTitle(original == nil ? "New practice plan" : "Edit practice plan")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(initial != draft)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if initial == draft { dismiss() } else { discarding = true } }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
            }
            .confirmationDialog("Discard your edits?", isPresented: $discarding, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
            .alert("Could not save plan", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                if changedElsewhere { Button("Review saved version") { dismiss() } }
                Button("OK", role: .cancel) {}
            } message: { Text(issue ?? "") }
        }
    }

    private func save() {
        do {
            try library.save(draft, replacing: original)
            didSave(draft.title.trimmingCharacters(in: .whitespacesAndNewlines))
            dismiss()
        } catch {
            changedElsewhere = (error as? PracticeIssue) == .changed
            issue = error.localizedDescription
        }
    }
}
