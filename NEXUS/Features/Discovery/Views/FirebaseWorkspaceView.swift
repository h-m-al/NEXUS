import Foundation
import SwiftUI

@MainActor
struct FirebaseWorkspaceView: View {
    let demoSession: DemoSessionViewModel
    @State private var model: FirebaseWorkspaceModel
    @State private var action = FirebaseAccessForm.Action.login
    @Environment(\.scenePhase) private var scenePhase
    @State private var checkedSavedSession = false
    @State private var retrySavedSession = false

    init(configuration: FirebaseConfiguration, demoSession: DemoSessionViewModel) {
        self.demoSession = demoSession
        let account = FirebaseIdentityService(configuration: configuration, sessionStore: KeychainFirebaseSessionStore(configuration: configuration))
        _model = State(initialValue: FirebaseWorkspaceModel(account: account))
    }

    private struct AccountScope: Hashable {
        let uid: String
        let coach: Bool
        let reviewer: Bool
    }

    var body: some View {
        Group {
            if let account = model.identity {
                Group {
                    if model.access == .available {
                        FirebaseAccountDesk(model: model, account: account)
                            .id(AccountScope(uid: account.userID, coach: account.isCoach, reviewer: account.isReviewer))
                    } else {
                        NavigationStack {
                            Form {
                                Section {
                                    switch model.access {
                                    case .suspended(let until):
                                        Label("Your account is suspended", systemImage: "lock.fill")
                                        LabeledContent("Access returns", value: until.formatted())
                                    case .checking: ProgressView("Checking account access")
                                    default: Text("Account access could not be verified. Check your connection and retry.")
                                    }
                                    Button("Check account access") { Task { await model.refreshAccountAccess() } }
                                    Button("Sign out", role: .destructive) { model.endSession() }
                                }
                            }.navigationTitle("Account access")
                        }
                    }
                }
                .task(id: scenePhase == .active ? account.userID : nil) {
                    guard scenePhase == .active else { return }
                    while !Task.isCancelled {
                        await model.refreshAccountAccess()
                        var wait: TimeInterval = 30
                        if case .suspended(let until) = model.access {
                            wait = max(1, min(30, until.timeIntervalSinceNow))
                        }
                        do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                    }
                }
            } else {
                NavigationStack {
                    Form {
                        FirebaseWorkspaceStatus(model: model)
                        Section {
                            Text("Find your people. Make the next game count.").foregroundStyle(NexusTheme.secondary)
                            NexusBrandHeader().padding(.vertical, 4)
                        }
                        if retrySavedSession { Button("Retry saved sign-in", action: restore) }
                        FirebaseAccessForm(model: model, action: $action)
                        Section {
                            NavigationLink("Explore the local demo") { DemoAccessView(model: demoSession) }
                            if UsageAnalytics.shared.isAvailable {
                                NavigationLink("Usage data settings") { AnalyticsPrivacyView() }
                            }
                        }
                        Section { Text(model.account.configuration.label).font(.footnote).foregroundStyle(.secondary) }
                    }
                    .disabled(model.busy)
                    .scrollDismissesKeyboard(.interactively)
                    .navigationTitle(action.title)
                }
            }
        }
        .tint(NexusTheme.accent)
        .task {
            if !checkedSavedSession {
                checkedSavedSession = true
                restore()
            }
        }
        .onChange(of: model.identity?.userID) { _, uid in
            retrySavedSession = false
            if uid == nil { action = .login }
        }
    }

    private func restore() {
        model.perform {
            do {
                let notice = try await model.restoreAccount()
                retrySavedSession = false
                return notice
            } catch {
                retrySavedSession = ![IdentityIssue.signInAgain, .accountDisabled].contains(error as? IdentityIssue ?? .unavailable)
                throw error
            }
        }
    }
}

@MainActor
private struct FirebaseWorkspaceStatus: View {
    let model: FirebaseWorkspaceModel

    var body: some View {
        if model.busy || model.notice != nil {
            Section {
                if model.busy { ProgressView("Working…") }
                if let notice = model.notice {
                    Label(notice, systemImage: model.failed ? "exclamationmark.circle" : "checkmark.circle")
                        .foregroundStyle(model.failed ? NexusTheme.danger : NexusTheme.text)
                        .accessibilityElement(children: .combine)
                }
            }
        }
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
                 : "Sign in to find squads, share clips and manage your sessions.")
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
            case .login, .register:
                return try await model.enterAccount(email: address, password: secret, registering: action == .register)
            case .reset:
                try await model.account.requestPasswordReset(email: address)
                return model.account.configuration.isEmulator
                    ? "For an eligible account, the emulator console displays a reset link."
                    : "For an eligible account, Firebase sends a reset email."
            }
        }
    }
}

@MainActor
private struct FirebaseAccountDesk: View {
    let model: FirebaseWorkspaceModel
    let account: ExternalIdentity
    @State private var display = AccountDisplaySettings()
    @State private var navigation: FirebaseWorkspaceNavigation
    @Environment(\.scenePhase) private var phase
    @State private var unreadWarning = false
    private struct WarningLookup: Equatable { let page: FirebaseWorkspacePage; let foreground: Bool }
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var selectedRoom = ""
    @State private var messagePeer: String?
    @State private var subject = ""
    @State private var reportedItem: String?
    @State private var reportedUID = ""
    @State private var loungeReport: LoungeReportTarget?
    @State private var reason = ""
    @State private var evidence = ""
    @State private var reportID = UUID()
    @State private var receipt = ""
    @State private var lastSubmittedReceipt: String?
    @State private var openLatestReceipt = false
    @State private var name = ""
    @State private var game = ""
    @State private var statement = ""
    @State private var result: ConnectedCase?

    init(model: FirebaseWorkspaceModel, account: ExternalIdentity) {
        self.model = model
        self.account = account
        _navigation = State(initialValue: FirebaseWorkspaceNavigation(account: account))
    }

    var body: some View {
        TabView(selection: Binding(get: { navigation.selected }, set: { navigation.select($0) })) {
            if navigation.moderating {
                Tab("Reports", systemImage: "flag", value: FirebaseWorkspaceTab.reports) { screen(.reports, title: "Reports") }
                Tab("Verify", systemImage: "checkmark.shield", value: FirebaseWorkspaceTab.verify) { screen(.verify, title: "Verify coaches") }
            } else {
                Tab("Reels", systemImage: "play.rectangle.on.rectangle", value: FirebaseWorkspaceTab.reels) { screen(.reels, title: "Reels") }
                Tab("Play", systemImage: "person.3", value: FirebaseWorkspaceTab.play) { screen(.play, title: "Play") }
                Tab(account.isCoach ? "Studio" : "Coaches", systemImage: "calendar", value: FirebaseWorkspaceTab.coaching) {
                    screen(.coaching, title: account.isCoach ? "Coach studio" : "Coaches")
                }
                Tab("Inbox", systemImage: "bubble.left.and.bubble.right", value: FirebaseWorkspaceTab.inbox) { screen(.inbox, title: "Inbox") }
            }
            Tab("Profile", systemImage: "person.crop.circle", value: FirebaseWorkspaceTab.profile) { screen(.profile, title: "Profile") }
        }
        .disabled(model.busy)
        .preferredColorScheme(display.appearance == .system ? nil : (display.appearance == .dark ? .dark : .light))
        .environment(\.nexusDefaultClipMute, display.muteClips)
        .transaction { if display.reduceMotion || systemReduceMotion { $0.disablesAnimations = true; $0.animation = nil } }
        .task(id: account.userID) {
            if let loaded = try? await FirebaseDisplaySettings(account: model.account).load() { display = loaded.settings }
        }
        .onChange(of: navigation.page) { _, _ in result = nil; model.clearMessage() }
        .task(id: WarningLookup(page: navigation.page, foreground: phase == .active)) {
            guard phase == .active, navigation.page != .warnings else { return }
            let unread = (try? await FirebasePlayerWarnings(account: model.account).hasUnread()) == true
            if !Task.isCancelled { unreadWarning = unread }
        }
    }

    private func screen(_ tab: FirebaseWorkspaceTab, title: String) -> some View {
        NavigationStack {
            Form {
                if navigation.selected == tab {
                    FirebaseWorkspaceStatus(model: model)
                    if unreadWarning && navigation.page != .warnings {
                        Section {
                            Button("Review your account warning", systemImage: "exclamationmark.bubble") { navigation.open(.warnings) }
                        }
                    }
                    if tab == .play || tab == .profile {
                        Section {
                            Picker(tab == .play ? "Play" : "Profile section",
                                   selection: Binding(get: { navigation.page }, set: { navigation.open($0) })) {
                                ForEach(navigation.pages(in: tab), id: \.self) { page in
                                    Text(page.rawValue).tag(page)
                                }
                            }.pickerStyle(.menu)
                        }
                    }
                    pageContent
                    if tab == .profile {
                        Section {
                            NavigationLink("Display and playback") {
                                AccountDisplayForm(service: .init(account: model.account)) { display = $0 }
                            }
                            if account.isCoach { Label("Verified coach", systemImage: "checkmark.seal") }
                            LabeledContent("Your account ID") { Text(account.userID).textSelection(.enabled) }
                            if account.isReviewer {
                                Button(navigation.moderating ? "Open player workspace" : "Open moderation workspace") {
                                    navigation.switchWorkspace()
                                }
                            }
                            Button("Sign out", role: .destructive) { model.endSession() }
                        } header: { Text("Account") } footer: { Text(model.account.configuration.label) }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .background(NexusTheme.background)
            .navigationTitle(title)
        }
    }

    @ViewBuilder private var pageContent: some View {
        switch navigation.page {
        case .report:
            Section {
                if let loungeReport {
                    LabeledContent("Lounge", value: loungeReport.room)
                    LabeledContent("Reporting", value: loungeReport.label)
                    Button("Choose another item") { startReport() }
                } else if let reportedItem {
                    Label(reportedItem, systemImage: "flag.fill")
                    Button("Choose another item") { startReport() }
                } else {
                    TextField("Item or content ID", text: $subject)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Menu("Choose a catalog highlight") {
                        ForEach(LocalHighlightRepository.catalog) { clip in
                            Button(clip.title + " · " + clip.game) { subject = clip.id }
                        }
                    }
                    TextField("Reported player’s account ID (optional)", text: $reportedUID)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                TextField("Reason", text: $reason, axis: .vertical)
                TextField("What happened?", text: $evidence, axis: .vertical).lineLimit(2...6)
                Button("Submit report") {
                    model.perform {
                        let id = reportID
                        let target = reportedUID.trimmingCharacters(in: .whitespacesAndNewlines)
                        try await model.cases.submitReport(id: id, subject: subject, reason: reason, evidence: evidence,
                                                           reportedUID: target.isEmpty ? nil : target)
                        receipt = id.uuidString
                        lastSubmittedReceipt = id.uuidString
                        reportID = UUID()
                        subject = ""; reason = ""; evidence = ""; reportedUID = ""; loungeReport = nil; reportedItem = nil
                        return "Report submitted. You can follow the decision in My reports."
                    }
                }.disabled([subject, reason, evidence].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            } footer: {
                Text(loungeReport != nil ? "The selected member and room are included with your description." :
                     reportedItem != nil ? "The original item is linked to your report. Describe what the moderator should check." :
                     "Include the item ID and describe what the moderator should check.")
            }
            if let lastSubmittedReceipt {
                Section("Latest report receipt") {
                    Text(lastSubmittedReceipt).textSelection(.enabled)
                    ShareLink(item: lastSubmittedReceipt) { Label("Save or share receipt", systemImage: "square.and.arrow.up") }
                    Button("Check this report") {
                        receipt = lastSubmittedReceipt
                        openLatestReceipt = true
                        navigation.open(.receipt)
                    }
                }
            }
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
                Button("Check my application") {
                    model.perform {
                        let saved = try await model.cases.record(.applications, id: account.userID)
                        result = saved
                        guard saved.status == "approved", !account.isCoach else { return nil }
                        let fresh = try await model.account.refreshRoles()
                        return fresh.isCoach ? "Your coach studio is ready." : "Approved. Coach access is being prepared. Check again shortly."
                    }
                }
            }
            if let result { ConnectedCaseSummary(record: result) }
        case .receipt:
            FirebaseReportReceipts(model: model)
            Section("Look up a receipt by ID") {
                TextField("Report ID", text: $receipt).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Check report") {
                    if let id = UUID(uuidString: receipt.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        lookup(.reports, id: id.uuidString)
                    }
                }.disabled(UUID(uuidString: receipt.trimmingCharacters(in: .whitespacesAndNewlines)) == nil)
            }
            .onChange(of: receipt) { _, _ in result = nil }
            .task {
                if openLatestReceipt {
                    openLatestReceipt = false
                    lookup(.reports, id: receipt)
                }
            }
            if let result { ConnectedCaseSummary(record: result) }
        case .highlights:
            FirebaseHighlightsForm(model: model, openRoom: { room in
                selectedRoom = room; navigation.open(.lounge)
            }, openMessages: { peer in
                messagePeer = peer; navigation.open(.messages)
            }) { subject, owner, title in
                startReport(subjectID: subject, owner: owner, title: title)
            }
        case .profile, .squads:
            FirebasePreferencesForm(model: model, showSettings: navigation.page == .profile) { room in
                selectedRoom = room
                navigation.open(.lounge)
            }
        case .warnings:
            FirebaseWarningsForm(model: model)
        case .gamer:
            FirebaseGamerProfileForm(model: model, uid: account.userID) { peer in
                messagePeer = peer
                navigation.open(.messages)
            }
        case .messages:
            FirebaseInboxForm(model: model, viewer: account.userID, requestedPeer: $messagePeer)
        case .lounge:
            FirebaseLoungeForm(model: model, initialRoom: selectedRoom) { member in
                startReport(subjectID: member.subject, member: member)
            }
        case .sessions:
            FirebaseCoachingForm(model: model, account: account)
        case .review, .verify:
            if account.isReviewer {
                if navigation.page == .review {
                    Section { NavigationLink("Review submitted clips") { CommunityClipReview(service: .init(account: model.account)) } }
                }
                FirebaseReviewerQueue(model: model, reviewer: account.userID,
                                      collection: navigation.page == .review ? .reports : .applications)
            }
        }
    }

    private func startReport(subjectID: String = "", owner: String? = nil, title: String? = nil, member: LoungeReportTarget? = nil) {
        reportedItem = title
        loungeReport = member
        subject = subjectID
        reportedUID = member?.memberUID ?? owner ?? ""
        reason = ""; evidence = ""; reportID = UUID()
        navigation.open(.report)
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
private struct FirebaseReportReceipts: View {
    let model: FirebaseWorkspaceModel
    @State private var rows: [ConnectedCase] = []
    @State private var next: FirebaseCaseService.ReceiptCursor?
    @State private var selected: ConnectedCase?
    @State private var loading = false
    @State private var loaded = false
    @State private var problem: String?

    var body: some View {
        Section("My reports") {
            if let problem { Text(problem).foregroundStyle(NexusTheme.danger) }
            if loaded && rows.isEmpty { Text("You haven’t submitted any reports.").foregroundStyle(.secondary) }
            ForEach(rows) { row in
                Button {
                    model.perform {
                        selected = try await model.cases.record(.reports, id: row.id)
                        return nil
                    }
                } label: {
                    VStack(alignment: .leading) {
                        Text(row.detail)
                        Text(ReviewStatus(rawValue: row.status)?.label ?? row.status).font(.caption)
                    }
                }
            }
            if loading { ProgressView("Loading receipts") }
            if next != nil { Button("Older reports") { Task { await load(more: true) } }.disabled(loading) }
            Button("Refresh reports") { Task { await load(more: false) } }.disabled(loading)
        }
        .task { await load(more: false) }
        .sheet(item: $selected) { item in
            NavigationStack {
                Form { ConnectedCaseSummary(record: item) }
                    .navigationTitle("Report receipt")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { selected = nil } } }
            }
        }
    }

    private func load(more: Bool) async {
        guard !loading, !more || next != nil else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await model.cases.myReports(after: more ? next : nil)
            try Task.checkCancellation()
            rows = more ? rows + page.records : page.records
            next = page.next
            loaded = true
            problem = nil
        } catch is CancellationError { }
        catch IdentityIssue.signInAgain { model.endSession() }
        catch { problem = error.localizedDescription }
    }
}

@MainActor
private struct ReportedContentPreview: View {
    let model: FirebaseWorkspaceModel
    let item: ConnectedCase
    @State private var source: FirebaseCaseService.Evidence?
    @State private var issue: String?
    @State private var muted = true
    @State private var attempt = 0

    var body: some View {
        Section("Original content") {
            if let source {
                switch source {
                case .comment(let text):
                    Label("Reported comment", systemImage: "text.bubble")
                    Text(text).textSelection(.enabled)
                case .clip(let title, let id):
                    Text(title).font(.headline)
                    UploadedClipPlayer(account: model.account, id: id, active: true, muted: $muted)
                        .aspectRatio(16 / 9, contentMode: .fit)
                    Button(muted ? "Unmute clip" : "Mute clip") { muted.toggle() }
                }
            } else if let issue {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(NexusTheme.danger)
                Button("Try again") { attempt += 1 }
            } else { ProgressView("Checking the original item") }
        }
        .task(id: attempt) {
            issue = nil
            do {
                let evidence = try await model.cases.evidence(for: item)
                try Task.checkCancellation()
                source = evidence
            } catch is CancellationError { }
            catch IdentityIssue.signInAgain { model.endSession() }
            catch { issue = error.localizedDescription }
        }
    }
}

private struct ConnectedCaseSummary: View {
    let record: ConnectedCase
    var showReviewer = false

    var body: some View {
        Section(record.collection == .reports ? "Reported content" : "Coach application") {
            LabeledContent(record.collection == .reports ? "Item" : "Applicant", value: record.subject)
            if let uid = record.reportedUID {
                LabeledContent("Reported account ID") { Text(uid).textSelection(.enabled) }
            }
            LabeledContent(record.collection == .reports ? "Reason" : "Game", value: record.detail)
            VStack(alignment: .leading, spacing: 6) {
                Text(record.collection == .reports ? "Evidence" : "Coaching experience").font(.subheadline.weight(.semibold))
                Text(record.evidence).textSelection(.enabled)
            }
        }
        if record.collection == .reports,
           let clip = LocalHighlightRepository.catalog.first(where: { $0.id == record.subject }) {
            ReportHighlightPreview(highlight: clip)
        }
        Section("Review history") {
            if let end = record.suspensionEndsAt {
                if record.status == "pending" { Text("Lounge suspension awaiting confirmation.") }
                LabeledContent("Suspension ends", value: end.formatted())
            }
            LabeledContent("Status", value: ReviewStatus(rawValue: record.status)?.label ?? record.status)
            if let date = record.submittedAt { LabeledContent("Submitted", value: date.formatted()) }
            if let date = record.reviewedAt { LabeledContent("Decision recorded", value: date.formatted()) }
            if let date = record.accountSuspensionEndsAt { LabeledContent("Account suspension ends", value: date.formatted()) }
            if let date = record.banAppliedAt { LabeledContent("Account access disabled", value: date.formatted()) }
            if let note = record.reviewNote { LabeledContent("Reviewer note", value: note) }
            if showReviewer, let reviewer = record.reviewerUID {
                LabeledContent("Reviewer ID") { Text(reviewer).textSelection(.enabled) }
            }
        }
    }
}

@MainActor
private struct FirebaseReviewerQueue: View {
    let model: FirebaseWorkspaceModel
    let reviewer: String
    let collection: CaseCollection
    @State private var status = ReviewStatus.pending
    @State private var rows: [ConnectedCase] = []
    @State private var next: FirebaseCaseService.ReviewCursor?
    @State private var loaded = false
    @State private var selected: ConnectedCase?
    @State private var decision = ""
    @State private var note = ""
    @State private var confirm = false
    @State private var filter = ConnectedCase.ReportFilter.all
    @State private var feedback = 0

    private var visible: [ConnectedCase] {
        guard collection == .reports else { return rows }
        let catalog = Set(LocalHighlightRepository.catalog.map(\.id))
        return rows.filter { filter.includes($0, catalogIDs: catalog) }
    }

    var body: some View {
        Section {
            Picker("Review status", selection: $status) {
                ForEach(collection.statuses) { option in Text(option.label).tag(option) }
            }
            .pickerStyle(.menu)
            if collection == .reports {
                Picker("Report type", selection: $filter) {
                    ForEach(ConnectedCase.ReportFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                if loaded {
                    LabeledContent("Matching reports", value: "\(visible.count) of \(rows.count) loaded")
                }
            }
            Button(loaded ? "Refresh queue" : "Load queue") { load(more: false) }
        }
        Section(status == .pending ? "Oldest submissions first" : "Most recent decisions first") {
            if loaded && visible.isEmpty {
                Text(next == nil ? "No records match these filters." : "No matches yet. Load more records to continue.").foregroundStyle(.secondary)
            }
            ForEach(visible) { item in
                Button {
                    selected = item
                    decision = item.decisions(for: reviewer).first ?? ""
                    note = item.suspensionRequestedAt == nil ? "" : (item.reviewNote ?? "")
                    model.clearMessage()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.displaySubject).font(.headline)
                                .foregroundStyle(NexusTheme.text).lineLimit(2)
                            Text(item.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                            if let time = status == .pending ? item.submittedAt : item.reviewedAt {
                                Text(time.formatted()).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .accessibilityElement(children: .combine)
                }
            }
            if next != nil { Button("Load more records") { load(more: true) } }
        }
        .onAppear { if !loaded { load(more: false) } }
        .sensoryFeedback(.success, trigger: feedback)
        .onChange(of: status) { _, _ in reset(); load(more: false) }
        .sheet(item: $selected) { item in
            NavigationStack {
                Form {
                    if model.busy { ProgressView("Saving decision") }
                    if model.failed, let message = model.notice {
                        Label(message, systemImage: "exclamationmark.circle").foregroundStyle(NexusTheme.danger)
                    }
                    ConnectedCaseSummary(record: item, showReviewer: true)
                    if item.status == "pending" && item.decisions(for: reviewer).isEmpty {
                        Label("Another moderator must review this submission.", systemImage: "person.2")
                    }
                    if !item.decisions(for: reviewer).isEmpty {
                        if item.removalPath != nil {
                            ReportedContentPreview(model: model, item: item)
                        }
                        Section("Decision") {
                            Picker("Outcome", selection: $decision) {
                                ForEach(item.decisions(for: reviewer), id: \.self) { outcome in
                                    Text(outcome == "removed" ? "Remove reported content" : (ReviewStatus(rawValue: outcome)?.label ?? outcome)).tag(outcome)
                                }
                            }
                            TextField(decision == "warned" ? "Private warning message for the player" : "Reason for the decision",
                                      text: $note, axis: .vertical).lineLimit(2...5)
                                .disabled(item.suspensionRequestedAt != nil)
                            Button(item.suspensionRequestedAt == nil ? "Review decision" : "Finish lounge suspension") { confirm = true }
                                .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                .confirmationDialog(confirmationTitle, isPresented: $confirm, titleVisibility: .visible) {
                                    Button("Confirm decision", role: .destructive) { save(item) }
                                    Button("Cancel", role: .cancel) { }
                                }
                        }
                    }
                }
                .disabled(model.busy)
                .scrollDismissesKeyboard(.interactively)
                .navigationTitle(item.collection == .reports ? "Review report" : "Review application")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { selected = nil }.disabled(model.busy) }
                }
            }
            .interactiveDismissDisabled(model.busy)
        }
    }

    private var confirmationTitle: String {
        switch decision {
        case "banned": "Permanently ban this account from NEXUS? This disables sign-in and access to connected services."
        case "accountSuspended": "Suspend this player's access to all connected NEXUS features for seven days?"
        case "suspended": "Confirm the seven-day lounge suspension for this reported account?"
        default: "Record \(decision) as the final outcome?"
        }
    }

    private func reset() { rows = []; next = nil; loaded = false; selected = nil; model.clearMessage() }

    private func load(more: Bool) {
        model.perform {
            let source = collection, filter = status
            let page = try await model.cases.reviewQueue(source, status: filter, after: more ? next : nil)
            guard source == collection, filter == status else { return nil }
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
            let outcome: String
            do {
                outcome = try await model.cases.review(item, decision: decision, note: note)
            } catch {
                // The first write may have succeeded before a timeout, or a second reviewer may have finished the case.
                if let latest = try? await model.cases.record(item.collection, id: item.id) {
                    if latest.status != "pending" {
                        rows.removeAll { $0.id == item.id }
                        selected = nil
                        return "Recorded outcome: " + (ReviewStatus(rawValue: latest.status)?.label ?? latest.status)
                    }
                    if latest.suspensionRequestedAt != nil {
                        selected = latest
                        decision = "suspended"
                        note = latest.reviewNote ?? ""
                        throw CaseServiceIssue.invalidInput("The suspension is awaiting confirmation. Use Finish lounge suspension to retry.")
                    }
                }
                throw error
            }
            rows.removeAll { $0.id == item.id }
            selected = nil
            feedback += 1
            return "Recorded outcome: " + (ReviewStatus(rawValue: outcome)?.label ?? outcome)
        }
    }
}
