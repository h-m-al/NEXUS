import Foundation
import SwiftUI

@MainActor
struct FirebaseWorkspaceView: View {
    let demoSession: DemoSessionViewModel
    @State private var model: FirebaseWorkspaceModel
    @State private var action = FirebaseAccessForm.Action.login

    init(configuration: FirebaseConfiguration, demoSession: DemoSessionViewModel) {
        self.demoSession = demoSession
        _model = State(initialValue: FirebaseWorkspaceModel(account: FirebaseIdentityService(configuration: configuration)))
    }

    var body: some View {
        Form {
            if model.busy || model.notice != nil {
                Section {
                    if model.busy { ProgressView("Contacting Firebase") }
                    if let notice = model.notice {
                        Label(notice, systemImage: model.failed ? "exclamationmark.circle" : "checkmark.circle")
                            .foregroundStyle(model.failed ? NexusTheme.danger : NexusTheme.text)
                            .accessibilityElement(children: .combine)
                    }
                }
            }
            if let account = model.identity {
                if account.isCoach { Section { Label("Verified coach", systemImage: "checkmark.seal") } }
                FirebaseAccountDesk(model: model, account: account)
                Section {
                    Button("Sign out", role: .destructive) { model.endSession() }
                }
            } else {
                Section {
                    Text("Find your people. Make the next game count.").foregroundStyle(NexusTheme.secondary)
                    NexusBrandHeader().padding(.vertical, 4)
                }
                FirebaseAccessForm(model: model, action: $action)
                Section {
                    NavigationLink("Explore the local demo") { DemoAccessView(model: demoSession) }
                    if UsageAnalytics.shared.isAvailable {
                        NavigationLink("Usage data settings") { AnalyticsPrivacyView() }
                    }
                }
            }
            Section { Text(model.account.configuration.label).font(.footnote).foregroundStyle(.secondary) }
        }
        .disabled(model.busy)
        .navigationTitle(model.identity == nil ? action.title : "Safety desk")
        .onDisappear { model.endSession() }
    }
}

@MainActor
private struct FirebaseAccessForm: View {
    enum Action: String, CaseIterable {
        case login = "Log in", register = "Create account", reset = "Reset"
        var title: String {
            switch self { case .login: "Welcome back"; case .register: "Create account"; case .reset: "Reset password" }
        }
    }
    let model: FirebaseWorkspaceModel
    @Binding var action: Action
    @State private var email = ""
    @State private var password = ""
    @State private var confirmation = ""

    var body: some View {
        Section {
            if action == .reset {
                Button("Back to sign in") { action = .login }
            } else {
                Picker("Account action", selection: $action) {
                    ForEach([Action.login, .register], id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            TextField("Email", text: $email)
                .textContentType(.emailAddress).textInputAutocapitalization(.never)
                .keyboardType(.emailAddress).autocorrectionDisabled()
            if action != .reset {
                SecureField("Password", text: $password)
                    .textContentType(action == .register ? .newPassword : .password)
            }
            if action == .register {
                SecureField("Confirm password", text: $confirmation).textContentType(.newPassword)
                if !confirmation.isEmpty && confirmation != password { Text("The passwords differ.").font(.footnote) }
            }
            Button(action: submit) {
                Text(action == .reset ? "Request password reset" : action.rawValue)
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                    .foregroundStyle(NexusTheme.onAccent)
            }
            .buttonStyle(.borderedProminent).tint(NexusTheme.accent)
            .disabled(email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          (action != .reset && password.isEmpty) || (action == .register && confirmation != password))
            if action == .login { Button("Forgot password?") { action = .reset } }
        } footer: {
            Text(model.account.configuration.isEmulator
                 ? "Use a test account on the Mac hosting the local Firebase emulators."
                 : "Sign in to your team’s Firebase project to submit reports and coach applications.")
        }
        .onChange(of: action) { _, _ in password = ""; confirmation = ""; model.clearMessage() }
    }

    private func submit() {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = password
        password = ""
        confirmation = ""
        model.perform {
            switch action {
            case .login: _ = try await model.account.signIn(email: address, password: secret)
            case .register: _ = try await model.account.register(email: address, password: secret)
            case .reset:
                try await model.account.requestPasswordReset(email: address)
                return model.account.configuration.isEmulator
                    ? "For an eligible account, the emulator console displays a reset link."
                    : "For an eligible account, Firebase sends a reset email."
            }
            return nil
        }
    }
}

@MainActor
private struct FirebaseAccountDesk: View {
    enum Area: String, CaseIterable { case report = "Report content", coach = "Coach application", receipt = "Check a report", lounge = "Lounge membership", review = "Review queue" }
    let model: FirebaseWorkspaceModel
    let account: ExternalIdentity
    @State private var area = Area.report
    @State private var subject = ""
    @State private var reason = ""
    @State private var evidence = ""
    @State private var reportID = UUID()
    @State private var receipt = ""
    @State private var name = ""
    @State private var game = ""
    @State private var statement = ""
    @State private var result: ConnectedCase?

    var body: some View {
        Section {
            Picker("Task", selection: $area) {
                ForEach(Area.allCases.filter { $0 != .review || account.isReviewer }, id: \.self) { Text($0.rawValue).tag($0) }
            }
        }
        .onChange(of: area) { _, _ in result = nil; model.clearMessage() }
        switch area {
        case .report:
            Section {
                TextField("Item or content ID", text: $subject)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Reason", text: $reason, axis: .vertical)
                TextField("What happened?", text: $evidence, axis: .vertical).lineLimit(2...6)
                Button("Submit report") {
                    model.perform {
                        let id = reportID
                        try await model.cases.submitReport(id: id, subject: subject, reason: reason, evidence: evidence)
                        receipt = id.uuidString
                        reportID = UUID()
                        subject = ""; reason = ""; evidence = ""
                        return "Report submitted. Keep your receipt to check the decision."
                    }
                }.disabled([subject, reason, evidence].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            } footer: {
                Text("Use the item’s stable identifier, such as a highlight ID. Describe what a reviewer should check.")
            }
            if !receipt.isEmpty { Section("Latest report receipt") { Text(receipt).textSelection(.enabled) } }
        case .coach:
            Section("Application") {
                TextField("Display name", text: $name)
                TextField("Game", text: $game)
                TextField("Coaching experience", text: $statement, axis: .vertical).lineLimit(2...6)
                Button("Submit application") {
                    model.perform {
                        try await model.cases.apply(displayName: name, game: game, statement: statement)
                        name = ""; game = ""; statement = ""; result = nil
                        return "Application submitted. Check its status below."
                    }
                }.disabled([name, game, statement].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                Button("Check my application") { lookup(.applications, id: account.userID) }
            }
            if let result { ConnectedCaseSummary(record: result) }
        case .receipt:
            Section("Report receipt") {
                TextField("Report ID", text: $receipt).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Check report") {
                    if let id = UUID(uuidString: receipt.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        lookup(.reports, id: id.uuidString)
                    }
                }.disabled(UUID(uuidString: receipt.trimmingCharacters(in: .whitespacesAndNewlines)) == nil)
            }
            if let result { ConnectedCaseSummary(record: result) }
        case .lounge:
            FirebaseLoungeForm(model: model)
        case .review:
            if account.isReviewer { FirebaseReviewerQueue(model: model, reviewer: account.userID) }
        }
    }

    private func lookup(_ collection: CaseCollection, id: String) {
        result = nil
        model.perform {
            result = try await model.cases.record(collection, id: id)
            return nil
        }
    }
}

@MainActor
private struct FirebaseLoungeForm: View {
    let model: FirebaseWorkspaceModel
    @State private var room = ""
    @State private var membership: FirebaseLoungeService.Membership?
    var body: some View {
        Section {
            TextField("Room ID", text: $room).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Check membership") { refresh() }.disabled(room.isEmpty)
            if let membership {
                LabeledContent("Members", value: "\(membership.count)")
                Button(membership.joined ? "Leave room" : "Join room") {
                    model.perform {
                        let service = FirebaseLoungeService(account: model.account)
                        try await service.setJoined(!membership.joined, room: room)
                        self.membership = nil
                        self.membership = try await service.membership(room: room)
                        return nil
                    }
                }
            }
        } footer: {
            Text("Membership is shared with signed-in accounts until you leave. This room does not transmit audio.")
        }
        .onChange(of: room) { _, _ in membership = nil; model.clearMessage() }
    }

    private func refresh() {
        membership = nil
        model.perform {
            membership = try await FirebaseLoungeService(account: model.account).membership(room: room)
            return nil
        }
    }
}

private struct ConnectedCaseSummary: View {
    let record: ConnectedCase
    var body: some View {
        Section("Record") {
            LabeledContent(record.collection == .reports ? "Item" : "Applicant", value: record.subject)
            Text(record.detail).font(.headline)
            Text(record.evidence)
            LabeledContent("Status", value: record.status.capitalized)
            if let note = record.reviewNote { LabeledContent("Reviewer note", value: note) }
        }
    }
}

@MainActor
private struct FirebaseReviewerQueue: View {
    let model: FirebaseWorkspaceModel
    let reviewer: String
    @State private var collection = CaseCollection.reports
    @State private var rows: [ConnectedCase] = []
    @State private var next: String?
    @State private var loaded = false
    @State private var selected: ConnectedCase?
    @State private var decision = ""
    @State private var note = ""
    @State private var confirm = false

    var body: some View {
        Section {
            Picker("Queue", selection: $collection) {
                ForEach(CaseCollection.allCases) { Text($0.title).tag($0) }
            }
            Button(loaded ? "Refresh queue" : "Load queue") { load(more: false) }
            if loaded && rows.isEmpty { Text("No records in this queue.").foregroundStyle(.secondary) }
            ForEach(rows) { item in
                Button {
                    selected = item; decision = item.collection.decisions[0]; note = ""; model.clearMessage()
                } label: {
                    VStack(alignment: .leading) {
                        Text(item.subject)
                        Text(item.status.capitalized).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            if next != nil { Button("Load more records") { load(more: true) } }
        }
        .onChange(of: collection) { _, _ in reset() }
        .sheet(item: $selected) { item in
            NavigationStack {
                Form {
                    if model.busy { ProgressView("Saving decision") }
                    if model.failed, let message = model.notice {
                        Label(message, systemImage: "exclamationmark.circle").foregroundStyle(NexusTheme.danger)
                    }
                    ConnectedCaseSummary(record: item)
                    if item.status == "pending" && item.owner != reviewer {
                        Section("Decision") {
                            Picker("Outcome", selection: $decision) {
                                ForEach(item.collection.decisions, id: \.self) { Text($0.capitalized).tag($0) }
                            }
                            TextField("Reason for the decision", text: $note, axis: .vertical).lineLimit(2...5)
                            Button("Review decision") { confirm = true }
                                .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                .confirmationDialog("Record \(decision) as the final outcome?", isPresented: $confirm, titleVisibility: .visible) {
                                    Button("Confirm decision", role: .destructive) { save(item) }
                                    Button("Cancel", role: .cancel) { }
                                }
                        }
                    }
                }
                .disabled(model.busy)
                .navigationTitle(item.collection == .reports ? "Review report" : "Review application")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { selected = nil }.disabled(model.busy) }
                }
            }
            .interactiveDismissDisabled(model.busy)
        }
    }

    private func reset() { rows = []; next = nil; loaded = false; selected = nil; model.clearMessage() }

    private func load(more: Bool) {
        model.perform {
            let page = try await model.cases.queue(collection, after: more ? next : nil)
            if more {
                let ids = Set(rows.map(\.id))
                rows.append(contentsOf: page.records.filter { !ids.contains($0.id) })
            } else { rows = page.records; selected = nil }
            loaded = true; next = page.next
            return nil
        }
    }

    private func save(_ item: ConnectedCase) {
        model.perform {
            try await model.cases.review(item, decision: decision, note: note)
            reset()
            return "Decision recorded. Reload the queue to see the latest records."
        }
    }
}
