import Foundation
import SwiftUI

/// Both routes use the same server record. Original report evidence is fetched
/// separately and only in the reviewer branch.
@MainActor
struct WarningAppealPanel: View {
    enum Access {
        case player(FirebasePlayerWarnings.Notice)
        case reviewer(String)
    }
    let account: FirebaseIdentityService
    let access: Access
    var confirmed: (WarningAppeal) -> Void = { _ in }
    @State private var row: WarningAppeal?
    @State private var original: ConnectedCase?
    @State private var loaded = false
    @State private var busy = false
    @State private var text = ""
    @State private var issue: String?
    @State private var confirmation: WarningAppeal.Status?
    @State private var completions = 0
    @FocusState private var writing: Bool
    @Environment(\.scenePhase) private var phase

    private var service: FirebaseWarningAppeals { FirebaseWarningAppeals(account: account) }
    private var dirty: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var valid: Bool { (try? WarningAppeal.explanation(text)) != nil }
    private var reviewer: Bool { if case .reviewer = access { true } else { false } }

    var body: some View {
        NavigationStack {
            Form {
                if let issue {
                    Section {
                        NexusFeedback(message: issue, problem: true)
                        Button("Check latest status") { Task { await load() } }
                            .accessibilityIdentifier("appeal.retry")
                    }
                }
                if busy { ProgressView("Checking warning appeal") }
                if loaded {
                    if let row {
                        history(row)
                        if reviewer, let original {
                            staffContext(original, row: row)
                        } else if row.status == .pending {
                            Button("Refresh decision", systemImage: "arrow.clockwise") { Task { await load() } }
                                .accessibilityIdentifier("appeal.refresh")
                        }
                    } else if case .player(let notice) = access {
                        Section {
                            StudioHeading(symbol: "envelope.open", eyebrow: "Private warning",
                                          title: notice.message, detail: notice.issuedAt.formatted())
                        }
                        explanation(title: "Ask for another review")
                        Section {
                            Button("Submit appeal") { review(.pending) }
                                .buttonStyle(StudioAction()).disabled(!valid)
                                .accessibilityIdentifier("appeal.submit")
                        } footer: {
                            Text("Only you and moderation staff can read this appeal. An independent moderator can withdraw or uphold the warning. You can appeal it once.")
                        }
                    }
                }
            }
            .privacySensitive()
            .nexusReadingColumn(maximum: 620)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Warning appeal")
            .navigationBarTitleDisplayMode(.inline)
            .disabled(busy)
            .modifier(StudioEditorExit(id: "appeal", dirty: dirty, busy: busy, keyboard: writing) { writing = false })
            .sensoryFeedback(.success, trigger: completions)
            .task { if !loaded { await load() } }
            .onChange(of: phase) { _, next in if next != .active { confirmation = nil; writing = false } }
            .alert(title(confirmation), isPresented: Binding(
                get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
            ), presenting: confirmation) { outcome in
                Button(actionName(outcome)) { Task { await send(outcome) } }
                Button("Cancel", role: .cancel) {}
            } message: { outcome in
                Text(outcome == .pending ? "Your explanation will be sent to moderation. You cannot edit it after submission."
                     : "The player will receive this explanation. The original private report will remain unchanged.")
            }
        }
    }

    @ViewBuilder private func history(_ appeal: WarningAppeal) -> some View {
        Section {
            StudioHeading(symbol: "doc.text", eyebrow: "Private appeal", title: appeal.status.label,
                          detail: appeal.submitted.formatted())
                .accessibilityIdentifier("appeal.receipt")
            if let reply = appeal.reply {
                Text(reply).textSelection(.enabled).accessibilityIdentifier("appeal.reply")
                if let date = appeal.decided { Text(date.formatted()).font(.footnote).foregroundStyle(NexusTheme.secondary) }
            }
        }
        Section("Original warning") { Text(appeal.message).textSelection(.enabled) }
        Section("Player’s explanation") { Text(appeal.statement).textSelection(.enabled) }
    }

    @ViewBuilder private func staffContext(_ original: ConnectedCase, row: WarningAppeal) -> some View {
        Section {
            LabeledContent("Item", value: original.displaySubject)
            Text(original.detail).font(.headline)
            Text(original.evidence).textSelection(.enabled)
        } header: { Text("Original report · Staff only") }
        if row.status == .pending {
            if row.canReview(original: original, as: account.identity?.userID ?? "") {
                explanation(title: "Explain the decision to the player")
                Section {
                    Button("Withdraw warning") { review(.withdrawn) }
                        .accessibilityIdentifier("appeal.withdraw")
                    Button("Uphold warning") { review(.upheld) }
                        .accessibilityIdentifier("appeal.uphold")
                } footer: {
                    Text("This review only affects the warning. Do not include names, account IDs or internal notes.")
                }
                .disabled(!valid)
            } else {
                Label("Another moderator must review this appeal.", systemImage: "person.2")
                    .accessibilityIdentifier("appeal.independent")
            }
        }
    }

    private func explanation(title: String) -> some View {
        Section {
            TextField("Explanation", text: $text, axis: .vertical).lineLimit(3...8).focused($writing)
                .accessibilityIdentifier("appeal.explanation")
        } header: { Text(title) } footer: {
            if dirty && !valid { Text(validation).foregroundStyle(NexusTheme.danger) }
            else { Text("8–500 characters. Leave out contact information and external links.") }
        }
    }

    private var validation: String {
        do { _ = try WarningAppeal.explanation(text); return "" }
        catch { return error.localizedDescription }
    }

    private func actionName(_ outcome: WarningAppeal.Status) -> String {
        switch outcome {
        case .pending: "Submit appeal"
        case .upheld: "Uphold warning"
        case .withdrawn: "Withdraw warning"
        }
    }

    private func title(_ outcome: WarningAppeal.Status?) -> String {
        actionName(outcome ?? .pending) + "?"
    }

    private func review(_ outcome: WarningAppeal.Status) {
        guard valid, !busy else { return }
        writing = false
        confirmation = outcome
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            switch access {
            case .player(let notice):
                let current = try await service.lookup(id: notice.id)
                guard current != nil || notice.appealedAt == nil else { throw CaseServiceIssue.invalidResponse }
                guard current == nil || current?.playerUID == account.identity?.userID else { throw CaseServiceIssue.denied }
                row = current
            case .reviewer(let id):
                guard account.identity?.isReviewer == true, let current = try await service.lookup(id: id) else {
                    throw CaseServiceIssue.denied
                }
                let report = try await FirebaseCaseService(account: account).record(.reports, id: id)
                try Task.checkCancellation()
                guard account.identity?.isReviewer == true, report.status == "warned",
                      report.reportedUID == current.playerUID else { throw CaseServiceIssue.invalidResponse }
                row = current
                original = report
            }
            if let row {
                if !reviewer || row.status != .pending { text = "" }
                confirmed(row)
            }
            loaded = true
        } catch is CancellationError { }
        catch {
            loaded = false
            issue = error.localizedDescription
        }
    }

    private func send(_ outcome: WarningAppeal.Status) async {
        guard !busy, phase == .active, loaded, valid else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            let result: WarningAppeal
            switch access {
            case .player(let notice):
                guard outcome == .pending, row == nil else { throw CaseServiceIssue.conflict }
                result = try await service.submit(notice, statement: text)
            case .reviewer:
                guard let row, let original, outcome != .pending else { throw CaseServiceIssue.conflict }
                result = try await service.decide(row, original: original, outcome: outcome, explanation: text)
            }
            row = result
            text = ""
            confirmed(result)
            completions += 1
        } catch is CancellationError { }
        catch { issue = error.localizedDescription }
    }
}

@MainActor
struct WarningAppealQueue: View {
    let account: FirebaseIdentityService
    @State private var filters: WarningAppeal.Status?
    @State private var query = ""
    @State private var items: [WarningAppeal] = []
    @State private var next: FirebaseWarningAppeals.Cursor?
    @State private var selected: WarningAppeal?
    @State private var busy = false
    @State private var problem: String?
    @State private var loaded = false
    @State private var reset = 0

    private var visible: [WarningAppeal] {
        guard account.identity?.isReviewer == true else { return [] }
        let search = ReviewQuery(query)
        return items.filter { row in
            (filters == nil || row.status == filters) &&
                search.includes([row.id, row.message, row.statement, row.status.label])
        }
    }

    var body: some View {
        Form {
            Section {
                TextField("Search loaded appeals", text: $query).autocorrectionDisabled()
                    .accessibilityIdentifier("appeal.search")
                StudioFilters(choices: [nil] + WarningAppeal.Status.allCases.map { Optional($0) },
                              selection: $filters, title: { $0?.label ?? "All" },
                              identifier: { "appeal.filter." + ($0?.rawValue ?? "all") }, reset: reset)
                if filters != nil || !query.isEmpty {
                    Button("Clear filters") { filters = nil; query = ""; reset += 1 }
                        .accessibilityIdentifier("appeal.clear")
                }
            }
            let matches = visible
            Section {
                if let problem {
                    NexusFeedback(message: problem, problem: true)
                    Button("Retry appeals") { Task { await load() } }.disabled(busy)
                }
                if busy { ProgressView("Checking appeals") }
                if loaded && matches.isEmpty && problem == nil {
                    Text(items.isEmpty ? "No warning appeals." : "No matches in the loaded appeals.")
                        .foregroundStyle(NexusTheme.secondary)
                }
                ForEach(matches) { row in
                    Button { selected = row } label: {
                        StudioCaseRow(symbol: "doc.text", title: row.message, context: row.statement,
                                      status: row.status.label, date: row.submitted, priority: row.status == .pending)
                    }
                    .buttonStyle(.plain).disabled(busy)
                    .accessibilityIdentifier("appeal.case." + row.id)
                }
                if next != nil {
                    Button("Load earlier appeals") { Task { await load(more: true) } }
                        .disabled(busy).accessibilityIdentifier("appeal.more")
                }
            } header: {
                Text("Showing \(matches.count) of \(items.count) loaded")
            } footer: {
                Text("Only a moderator who wasn’t involved in the original case can decide an appeal.")
            }
            .listRowBackground(NexusTheme.surface)
        }
        .privacySensitive()
        .navigationTitle("Warning appeals")
        .navigationBarTitleDisplayMode(.inline)
        .nexusReadingColumn()
        .scrollDismissesKeyboard(.interactively)
        .muteForPrivateTask()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await load() } }
                    .disabled(busy).accessibilityIdentifier("appeal.reload")
            }
        }
        .studioSheet(item: $selected) { item in
            WarningAppealPanel(account: account, access: .reviewer(item.id)) { current in
                if let index = items.firstIndex(where: { $0.id == current.id }) { items[index] = current }
            }
        }
        .task { if !loaded { await load() } }
    }

    private func load(more: Bool = false) async {
        guard !busy, !more || next != nil else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            let page = try await FirebaseWarningAppeals(account: account).page(after: more ? next : nil)
            try Task.checkCancellation()
            let combined = (more ? items : []) + page.appeals
            guard Set(combined.map(\.id)).count == combined.count else { throw CaseServiceIssue.invalidResponse }
            items = combined
            next = page.next
            loaded = true
        } catch is CancellationError { }
        catch {
            if account.identity?.isReviewer != true || (error as? CaseServiceIssue) == .denied {
                items = []; next = nil; loaded = false
            }
            problem = error.localizedDescription
        }
    }
}
