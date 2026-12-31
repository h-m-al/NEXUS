import Foundation
import SwiftUI

private enum NexusAuthInput: Hashable { case email, password, confirmation }

private extension EnvironmentValues {
    @Entry var workspaceDetailReturnRequest = 0
    @Entry var workspaceBackTap = 0
}

private nonisolated struct WorkspaceBackItem: Equatable, Sendable {
    let title: String
    let identifier: String
    let enabled: Bool
}

private nonisolated struct WorkspaceBackKey: PreferenceKey {
    static let defaultValue: WorkspaceBackItem? = nil
    static func reduce(value: inout WorkspaceBackItem?, nextValue: () -> WorkspaceBackItem?) {
        value = nextValue() ?? value
    }
}

/// A Form can expand a Section into multiple rows. Only the enclosing
/// screen installs a toolbar button, regardless of how many rows are visible.
@MainActor
private struct WorkspaceBackBar: ViewModifier {
    @State private var item: WorkspaceBackItem?
    @State private var tap = 0

    func body(content: Content) -> some View {
        content
            .environment(\.workspaceBackTap, tap)
            .onPreferenceChange(WorkspaceBackKey.self) { [selection = $item] next in
                selection.wrappedValue = next
            }
            .toolbar {
                if let item {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(LocalizedStringKey(item.title), systemImage: "chevron.backward") { tap &+= 1 }
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier(item.identifier)
                            .disabled(!item.enabled)
                    }
                }
            }
    }
}

@MainActor
struct WorkspaceDetailBack: ViewModifier {
    @Environment(\.workspaceDetailReturnRequest) private var request
    @Environment(\.workspaceBackTap) private var tap
    let title: String
    let identifier: String
    var visible = true
    var enabled = true
    var allowsRetap = false
    let action: () -> Void

    func body(content: Content) -> some View {
        content
            .preference(key: WorkspaceBackKey.self, value: visible
                ? WorkspaceBackItem(title: title, identifier: identifier, enabled: enabled) : nil)
            .onChange(of: tap) { _, _ in
                guard visible, enabled else { return }
                action()
            }
            .onChange(of: request) { _, _ in
                guard visible, enabled, allowsRetap else { return }
                action()
            }
    }
}

@MainActor
struct FirebaseWorkspaceView: View {
    @FocusState private var authInput: NexusAuthInput?
    let demoSession: DemoSessionViewModel?
    @State private var model: FirebaseWorkspaceModel
    @State private var draft = AccountEntryDraft()
    @Environment(\.scenePhase) private var scenePhase
    @State private var checkedSavedSession = false
    @State private var retrySavedSession = false

    init(configuration: FirebaseConfiguration, demoSession: DemoSessionViewModel?) {
        self.demoSession = demoSession
        // An isolated run still uses real authentication for connected access,
        // but must never read, replace or clear another installation’s session.
        let store = NexusFiles.demoRun == nil ? KeychainFirebaseSessionStore(configuration: configuration) : nil
        let account = FirebaseIdentityService(configuration: configuration, sessionStore: store)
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
                                            .font(.headline)
                                        if let reason = model.restrictionReason {
                                            LabeledContent("Reason", value: reason.rawValue)
                                        }
                                        LabeledContent("Access returns", value: until.formatted())
                                    case .checking: ProgressView("Checking account access")
                                    default: Text("Account access could not be verified. Check your connection and retry.")
                                    }
                                    Button("Check account access") { Task { await model.refreshAccountAccess() } }
                                    Button("Sign out", role: .destructive) { model.endSession() }
                                        .accessibilityIdentifier("account.logout")
                                }
                            }
                            .nexusReadingColumn(maximum: 600)
                            .navigationTitle("Account access")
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
                        Section {
                            NexusBrandHeader().padding(.vertical, 4)
                            if model.account.configuration.isEmulator {
                                Label("Local testing only", systemImage: "desktopcomputer")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NexusTheme.gold)
                                Text("For live accounts, open the private Xcode project created by the team’s Mac launcher.")
                                    .font(.footnote).foregroundStyle(NexusTheme.secondary)
                            }
                            if let demoSession {
                                NavigationLink("Explore the local demo") { DemoAccessView(model: demoSession) }
                            }
                        }
                        if retrySavedSession { Button("Retry saved sign-in", action: restore) }
                        FirebaseAccessForm(model: model, draft: $draft, focus: $authInput)
                        if UsageAnalytics.shared.isAvailable {
                            Section { NavigationLink("Usage data settings") { AnalyticsPrivacyView() } }
                        }
                        Section {
                            Text(model.account.configuration.label).font(.footnote).foregroundStyle(NexusTheme.secondary)
                                .accessibilityIdentifier("auth.service")
                        }
                    }
                    .disabled(model.busy)
                    .scrollDismissesKeyboard(.interactively)
                    .nexusReadingColumn(maximum: 610)
                    .navigationTitle(draft.action.title)
                    .toolbar {
                        if authInput != nil {
                            ToolbarItemGroup(placement: .keyboard) {
                                Spacer()
                                Button("Done") { authInput = nil }
                                    .accessibilityIdentifier("auth.dismissKeyboard")
                            }
                        }
                    }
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
            draft = AccountEntryDraft()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { draft.clearSecret() }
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
                    NexusFeedback(message: notice, problem: model.failed)
                }
            }
        }
    }
}

@MainActor
struct WorkspaceFormHeader: View {
    let model: FirebaseWorkspaceModel
    let showWarning: Bool
    let openWarnings: () -> Void

    var body: some View {
        FirebaseWorkspaceStatus(model: model)
        if showWarning {
            Section {
                Button("Review your account warning", systemImage: "exclamationmark.bubble", action: openWarnings)
            }
        }
    }
}

@MainActor
private struct FirebaseAccessForm: View {
    let model: FirebaseWorkspaceModel
    @Binding var draft: AccountEntryDraft
    @FocusState.Binding var focus: NexusAuthInput?
    @AccessibilityFocusState private var noticeFocus: Bool
    @State private var requestedValidation = false

    private var mode: Binding<AccountEntryDraft.Action> {
        Binding(get: { draft.action }, set: { next in
            focus = nil
            requestedValidation = false
            model.clearMessage()
            draft.select(next)
        })
    }

    var body: some View {
        Section {
            if draft.action == .reset {
                Button("Back to sign in") { mode.wrappedValue = .login }
                Text("Enter the email you use for NEXUS.").foregroundStyle(NexusTheme.secondary)
            } else {
                Picker("Account action", selection: mode) {
                    ForEach([AccountEntryDraft.Action.login, .register], id: \.self) { Text($0.rawValue).tag($0) }
                }
                .nexusSelection()
                .accessibilityIdentifier("auth.mode")
            }
            TextField("Email", text: $draft.email)
                .focused($focus, equals: .email)
                .submitLabel(draft.action == .reset ? .done : .next)
                .onSubmit {
                    if draft.action == .reset { submit() } else { focus = .password }
                }
                .textContentType(.emailAddress).textInputAutocapitalization(.never)
                .keyboardType(.emailAddress).autocorrectionDisabled()
                .privacySensitive()
                .accessibilityIdentifier("auth.email")
            if draft.action != .reset {
                SecureField("Password", text: $draft.password)
                    .focused($focus, equals: .password)
                    .submitLabel(draft.action == .register ? .next : .go)
                    .onSubmit {
                        if draft.action == .register { focus = .confirmation } else { submit() }
                    }
                    .textContentType(draft.action == .register ? .newPassword : .password)
                    .privacySensitive()
                    .accessibilityIdentifier("auth.password")
            }
            if draft.action == .register {
                SecureField("Confirm password", text: $draft.confirmation).textContentType(.newPassword)
                    .focused($focus, equals: .confirmation).submitLabel(.go)
                    .onSubmit { submit() }
                    .privacySensitive()
                    .accessibilityIdentifier("auth.confirmation")
            }
            if let message = model.notice {
                Label(model.account.configuration.isEmulator && message == IdentityIssue.unavailable.localizedDescription
                      ? "The Firebase emulator is unavailable. Start the local services on this Mac, or open the hosted project for live sign-in."
                      : message, systemImage: model.failed ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(model.failed ? NexusTheme.danger : NexusTheme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityFocused($noticeFocus)
                    .accessibilityIdentifier("auth.notice")
            } else if let issue = draft.issue, requestedValidation || !draft.confirmation.isEmpty ||
                        (!draft.address.isEmpty && !draft.validAddress && focus != .email) {
                Label(issue, systemImage: "info.circle").font(.footnote).foregroundStyle(NexusTheme.secondary)
            }
            Button(action: submit) {
                Group {
                    if model.busy {
                        ProgressView().tint(NexusTheme.secondary).accessibilityLabel("Checking account")
                    } else {
                        Text(draft.action == .reset ? "Request password reset" : draft.action.rawValue)
                    }
                }
            }
            .accessibilityIdentifier("auth.submit")
            .buttonStyle(StudioAction())
            .disabled(model.busy || draft.issue != nil)
            if draft.action == .login {
                Button("Forgot password?") { focus = nil; mode.wrappedValue = .reset }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("auth.forgot")
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if draft.action == .register { Text("Use at least 6 characters. Enter the same password twice.") }
                Text(model.account.configuration.isEmulator
                     ? "Use only test accounts on the Mac running the local Firebase emulators."
                     : "Sign in to find squads, share clips and manage your sessions.")
            }
        }
        .onChange(of: model.notice) { _, value in noticeFocus = value != nil }
        .onChange(of: draft.email) { _, _ in
            if !model.busy { model.clearMessage() }
        }
        .onChange(of: draft.password) { _, new in
            if !model.busy && !new.isEmpty { model.clearMessage() }
        }
    }

    private func submit() {
        guard !model.busy else { return }
        guard draft.issue == nil else {
            requestedValidation = true
            if !draft.validAddress { focus = .email }
            else if draft.action == .login || draft.password.count < 6 { focus = .password }
            else { focus = .confirmation }
            return
        }
        let action = draft.action, address = draft.address, secret = draft.password
        focus = nil
        requestedValidation = false
        model.perform {
            switch action {
            case .login, .register:
                let message = try await model.enterAccount(email: address, password: secret, registering: action == .register)
                return message ?? (action == .register ? "Account created. Open Profile → Account security to verify your email." : nil)
            case .reset:
                return try await model.requestReset(email: address)
            }
        }
        draft.clearSecret()
    }
}

private extension FirebaseWorkspacePage {
    var symbol: String {
        switch self {
        case .gamer: "person.crop.circle"
        case .profile: "slider.horizontal.3"
        case .coach: "sportscourt"
        case .report, .review: "flag"
        case .receipt: "doc.text"
        case .warnings: "exclamationmark.bubble"
        case .highlights: "play.rectangle.on.rectangle"
        case .squads: "person.3.fill"
        case .lounge: "waveform"
        case .sessions: "calendar"
        case .messages: "bubble.left.and.bubble.right"
        case .verify: "checkmark.shield"
        }
    }
}

@MainActor
private struct FirebaseAccountDesk: View {
    let model: FirebaseWorkspaceModel
    let account: ExternalIdentity
    @State private var display = AccountDisplaySettings()
    private var accountMode: InterfaceAppearance {
        InterfaceAppearance(rawValue: display.appearance.rawValue) ?? .dark
    }
    @State private var preferencesChangedInForm = false
    @State private var loadedDisplayFor: String?
    @State private var displayUnavailable = false
    @State private var navigation: FirebaseWorkspaceNavigation
    @State private var reels = FirebaseReelsSession()
    @State private var coaching: FirebaseCoachingForm.Context
    @State private var reportFilters = ReviewerFilters()
    @State private var applicationFilters = ReviewerFilters()
    @State private var requestedGame: CommunityGame?
    @State private var squadFilters = LobbyFilters()
    @State private var squadEditor = SquadPreferenceEditor()
    @Environment(\.scenePhase) private var phase
    @State private var unreadWarning = false
    private struct WarningLookup: Equatable { let page: FirebaseWorkspacePage; let foreground: Bool }
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private enum ReportField: Hashable { case subject, reportedUID, reason, details }
    @FocusState private var reportFocus: ReportField?
    @State private var selectedRoom = ""
    @State private var messagePeer: String?
    @State private var report = ConnectedReportDraft()
    @State private var replacingReport: ConnectedReportDraft?
    @State private var confirmLogout = false
    @State private var receipt = ""
    @State private var lastSubmittedReceipt: String?
    @State private var openLatestReceipt = false
    @State private var applicationDraft = FirebaseApplicantForm.Draft()
    @State private var result: ConnectedCase?

    init(model: FirebaseWorkspaceModel, account: ExternalIdentity) {
        self.model = model
        self.account = account
        _navigation = State(initialValue: FirebaseWorkspaceNavigation(account: account))
        _coaching = State(initialValue: FirebaseCoachingForm.Context(page: account.isCoach ? .desk : .browse))
    }

    var body: some View {
        TabView(selection: Binding(get: { navigation.selected }, set: { navigation.select($0) })) {
            if navigation.moderating {
                Tab("Reports", systemImage: "flag", value: FirebaseWorkspaceTab.reports) { screen(.reports, title: "Reports") }
                Tab("Verify", systemImage: "checkmark.shield", value: FirebaseWorkspaceTab.verify) { screen(.verify, title: "Verify coaches") }
            } else {
                Tab("Reels", systemImage: "play.rectangle.on.rectangle", value: FirebaseWorkspaceTab.reels) { screen(.reels, title: "Reels") }
                Tab("Play", systemImage: "person.3.fill", value: FirebaseWorkspaceTab.play) { screen(.play, title: "Play") }
                Tab(account.isCoach ? "Studio" : "Coaches", systemImage: "calendar", value: FirebaseWorkspaceTab.coaching) {
                    screen(.coaching, title: account.isCoach ? "Coach studio" : "Coaches")
                }
                Tab("Inbox", systemImage: "bubble.left.and.bubble.right", value: FirebaseWorkspaceTab.inbox) { screen(.inbox, title: "Inbox") }
            }
            Tab("Profile", systemImage: "person.crop.circle", value: FirebaseWorkspaceTab.profile) { screen(.profile, title: "Profile") }
        }
        .disabled(model.busy)
        .modifier(ConnectedVoiceDock(model: model))
        .alert("Replace your report draft?", isPresented: Binding(
            get: { replacingReport != nil }, set: { if !$0 { replacingReport = nil } }
        ), presenting: replacingReport) { next in
            Button("Replace draft", role: .destructive) { showReport(next) }
            Button("Keep draft", role: .cancel) {}
        } message: { _ in
            Text("Your unsent reason and evidence belong to the original item. Starting another report will clear them.")
        }
        .alert("Sign out and discard your drafts?", isPresented: $confirmLogout) {
            Button("Sign out and discard", role: .destructive) { model.endSession() }
            Button("Keep editing", role: .cancel) {}
        } message: { Text("Unsaved changes on this device will be lost. Your submitted activity stays on your account.") }
        .preference(key: AccountAppearanceKey.self, value: accountMode)
        .environment(\.workspaceDetailReturnRequest, navigation.detailReturnRequest)
        .environment(\.nexusAccountAppearance, accountMode)
        .environment(\.nexusDefaultClipMute, display.muteClips)
        .environment(\.nexusQuietMotion, display.reduceMotion || systemReduceMotion)
        .transaction { if display.reduceMotion || systemReduceMotion { $0.disablesAnimations = true; $0.animation = nil } }
        .task(id: phase == .active ? account.userID : nil) {
            guard phase == .active, loadedDisplayFor != account.userID, !preferencesChangedInForm else { return }
            let loaded = try? await FirebaseDisplaySettings(account: model.account).load()
            guard !Task.isCancelled, account.userID == model.account.identity?.userID, !preferencesChangedInForm else { return }
            guard let loaded, loaded.uid == account.userID else { displayUnavailable = true; return }
            displayUnavailable = false
            display = loaded.settings
            loadedDisplayFor = account.userID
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
            if tab == .reels {
                if navigation.selected == .reels {
                    VStack(spacing: 8) {
                        FirebaseWorkspaceStatus(model: model)
                        if unreadWarning {
                            Button("Review your account warning", systemImage: "exclamationmark.bubble") {
                                navigation.open(.warnings)
                            }.padding(.horizontal).frame(minHeight: 44)
                        }
                        pageContent
                    }
                    .frame(maxWidth: 740).frame(maxWidth: .infinity)
                    .background(NexusTheme.background)
                    .navigationTitle(title)
                }
            } else {
                workspaceForm(tab, title: title)
            }
        }
    }

    private var formHeader: WorkspaceFormHeader {
        WorkspaceFormHeader(model: model, showWarning: unreadWarning && navigation.page != .warnings) {
            navigation.open(.warnings)
        }
    }

    private func workspaceForm(_ tab: FirebaseWorkspaceTab, title: String) -> some View {
        workspaceBody(tab)
        .modifier(WorkspaceBackBar())
        .scrollDismissesKeyboard(.interactively)
        .nexusReadingColumn(maximum: 760)
        .navigationTitle(title)
            .toolbar {
                if navigation.selected == tab && navigation.page == .report && reportFocus != nil {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") { reportFocus = nil }.accessibilityIdentifier("report.dismissKeyboard")
                    }
                }
            }
    }

    @ViewBuilder private func workspaceBody(_ tab: FirebaseWorkspaceTab) -> some View {
        if (tab == .coaching || tab == .inbox) && navigation.selected == tab {
            // Cross-section sheets belong to the Form, independent of row visibility.
            pageContent
        } else {
            standardForm(tab)
        }
    }

    private func standardForm(_ tab: FirebaseWorkspaceTab) -> some View {
        Form {
            if navigation.selected == tab {
                formHeader
                if tab == .play {
                    Section {
                        Picker("Play", selection: Binding(get: { navigation.page }, set: { navigation.open($0) })) {
                            Text("Squad finder").tag(FirebaseWorkspacePage.squads)
                            Text("Lounges").tag(FirebaseWorkspacePage.lounge)
                        }.nexusSelection().accessibilityIdentifier("play.section")
                    }
                } else if tab == .profile {
                    Section {
                        Picker("Profile section", selection: Binding(get: { navigation.page }, set: { navigation.open($0) })) {
                            ForEach(navigation.pages(in: tab), id: \.self) { page in
                                Label(page.rawValue, systemImage: page.symbol).tag(page)
                            }
                        }
                        .pickerStyle(.menu)
                        .accessibilityHint("Choose a profile, squad or safety task")
                        .accessibilityIdentifier("profile.section")
                    }
                }
                pageContent
                if tab == .profile {
                    Section {
                        NavigationLink { AccountSecurityForm(model: model) } label: {
                            Label("Account security", systemImage: "lock.shield")
                        }
                        .accessibilityIdentifier("settings.security")
                        NavigationLink { StudioPrivacyGuide(connected: true) } label: {
                            Label("Privacy and safety", systemImage: "hand.raised")
                        }
                        .accessibilityIdentifier("settings.safety")
                        NavigationLink { FriendsAndPrivacyView(model: model, viewer: account.userID) } label: {
                            Label("Friends and privacy", systemImage: "person.2")
                        }
                        .accessibilityIdentifier("settings.friends")
                        if displayUnavailable {
                            NexusFeedback(message: "Saved preferences couldn’t load. Open Display and playback to retry.", problem: true)
                        }
                        NavigationLink {
                            AccountDisplayForm(service: .init(account: model.account)) { confirmed in
                                preferencesChangedInForm = true
                                displayUnavailable = false
                                display = confirmed
                            }
                        } label: {
                            Label("Display and playback", systemImage: "circle.lefthalf.filled")
                        }
                        .accessibilityIdentifier("settings.display")
                    } header: { Text("Settings") }
                    Section {
                        if account.isCoach { Label("Verified coach", systemImage: "checkmark.seal") }
                        LabeledContent("Your account ID") {
                            Text(account.userID).font(.callout.monospaced()).textSelection(.enabled).privacySensitive()
                        }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("Your account ID")
                            .accessibilityValue(account.userID)
                            .accessibilityIdentifier("account.identity")
                        if account.isReviewer {
                            Button(navigation.moderating ? "Open player workspace" : "Open moderation workspace") {
                                navigation.switchWorkspace()
                            }
                            .accessibilityIdentifier("account.switchWorkspace")
                        }
                        Button("Sign out", role: .destructive) {
                            if unsaved { confirmLogout = true } else { model.endSession() }
                        }
                        .accessibilityIdentifier("account.logout")
                    } header: { Text("Account") } footer: { Text(model.account.configuration.label) }
                }
            }
        }
    }

    @ViewBuilder private var pageContent: some View {
        switch navigation.page {
        case .report:
            Section {
                if let loungeReport = report.member {
                    LabeledContent("Lounge", value: loungeReport.room)
                    LabeledContent("Reporting", value: loungeReport.label)
                        .accessibilityIdentifier("report.participant")
                    Button("Choose another item") { startReport() }
                } else if let reportedItem = report.item {
                    Label(reportedItem, systemImage: "flag.fill")
                    Button("Choose another item") { startReport() }
                } else {
                    TextField("Item or content ID", text: $report.subject)
                        .focused($reportFocus, equals: .subject)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Menu("Choose a catalog highlight") {
                        ForEach(LocalHighlightRepository.catalog) { clip in
                            Button(clip.title + " · " + clip.game) { report.subject = clip.id }
                        }
                    }
                    TextField("Reported player’s account ID (optional)", text: $report.reportedUID)
                        .focused($reportFocus, equals: .reportedUID)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                TextField("Reason", text: $report.reason, axis: .vertical).lineLimit(1...4).privacySensitive()
                    .focused($reportFocus, equals: .reason)
                    .accessibilityIdentifier("report.reason")
                TextField("What happened?", text: $report.evidence, axis: .vertical).lineLimit(2...6).privacySensitive()
                    .focused($reportFocus, equals: .details)
                    .accessibilityIdentifier("report.evidence")
                if let issue = report.issue { NexusFeedback(message: issue, problem: true) }
                Button("Submit report") {
                    reportFocus = nil
                    let sending = report
                    model.perform {
                        let target = sending.reportedUID.trimmingCharacters(in: .whitespacesAndNewlines)
                        try await model.cases.submitReport(id: sending.id, subject: sending.subject, reason: sending.reason,
                                                           evidence: sending.evidence, reportedUID: target.isEmpty ? nil : target)
                        guard report.id == sending.id else { return nil }
                        receipt = sending.id.uuidString
                        lastSubmittedReceipt = sending.id.uuidString
                        report = ConnectedReportDraft()
                        return "Report submitted. You can follow the decision in My reports."
                    }
                }
                .buttonStyle(StudioAction())
                .accessibilityIdentifier("report.submit")
                .disabled(!report.ready)
            } footer: {
                Text(report.member != nil ? "The selected member and room are included with your description." :
                     report.item != nil ? "The original item is linked to your report. Describe what the moderator should check." :
                     "Include the item ID and describe what the moderator should check.")
            }
            .muteForPrivateTask()
            if let lastSubmittedReceipt {
                Section("Latest report receipt") {
                    Label("Submitted for review", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(NexusTheme.accent).font(.headline).accessibilityIdentifier("report.recorded")
                    Text(lastSubmittedReceipt).font(.callout.monospaced()).textSelection(.enabled)
                        .accessibilityIdentifier("report.id")
                    ShareLink(item: lastSubmittedReceipt) { Label("Save or share receipt", systemImage: "square.and.arrow.up") }
                    Button("Check this report") {
                        receipt = lastSubmittedReceipt
                        openLatestReceipt = true
                        navigation.open(.receipt)
                    }.accessibilityIdentifier("report.check")
                }
            }
        case .coach:
            FirebaseApplicantForm(model: model, draft: $applicationDraft)
        case .receipt:
            FirebaseReportReceipts(model: model)
            Section("Look up a receipt by ID") {
                TextField("Report ID", text: $receipt).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Check report") {
                    if let id = ConnectedCase.reportID(from: receipt) {
                        lookup(.reports, id: id)
                    }
                }.disabled(ConnectedCase.reportID(from: receipt) == nil)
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
            FirebaseHighlightsForm(model: model, state: reels, findTeam: { game in
                requestedGame = game
                navigation.open(.squads)
            }, openRoom: { room in
                selectedRoom = room; navigation.open(.lounge)
            }, openMessages: { peer in
                messagePeer = peer; navigation.open(.messages)
            }) { subject, owner, title in
                startReport(subjectID: subject, owner: owner, title: title)
            }
        case .profile, .squads:
            FirebasePreferencesForm(model: model, requestedGame: $requestedGame, filters: $squadFilters,
                                    editor: $squadEditor, showSettings: navigation.page == .profile) { room in
                selectedRoom = room
                navigation.open(.lounge)
            }
        case .warnings:
            FirebaseWarningsForm(model: model)
        case .gamer:
            FirebaseGamerProfileForm(model: model, uid: account.userID) { peer in
                messagePeer = peer
                navigation.open(.messages)
            } reportPlayer: { id, handle in
                startReport(subjectID: "player-" + id, owner: id, title: "Player @" + handle)
            }
        case .messages:
            FirebaseInboxForm(model: model, viewer: account.userID, header: formHeader, requestedPeer: $messagePeer)
        case .lounge:
            FirebaseLoungeForm(model: model, selectedRoom: $selectedRoom) { member in
                startReport(subjectID: member.subject, member: member)
            }
        case .sessions:
            FirebaseCoachingForm(model: model, account: account, header: formHeader, context: $coaching) { peer in
                messagePeer = peer
                navigation.open(.messages)
            }
        case .review, .verify:
            if account.isReviewer {
                if navigation.page == .review {
                    Section {
                        NavigationLink("Review submitted clips") { CommunityClipReview(service: .init(account: model.account)) }
                            .accessibilityIdentifier("review.clips")
                        NavigationLink { AdminActivityView(model: model) } label: {
                            Label("Community analytics", systemImage: "chart.bar")
                        }
                        .accessibilityIdentifier("review.analytics")
                        if model.account.configuration.isEmulator {
                            NavigationLink { WarningAppealQueue(account: model.account) } label: {
                                Label("Warning appeals", systemImage: "doc.text")
                            }
                            .accessibilityIdentifier("review.appeals")
                        }
                    }
                }
                FirebaseReviewerQueue(model: model, reviewer: account.userID,
                                      collection: navigation.page == .review ? .reports : .applications,
                                      filters: navigation.page == .review ? $reportFilters : $applicationFilters)
                    .id(navigation.page)
            }
        }
    }

    private func startReport(subjectID: String = "", owner: String? = nil, title: String? = nil, member: LoungeReportTarget? = nil) {
        let target = ConnectedReportDraft(subject: subjectID, reportedUID: member?.memberUID ?? owner ?? "",
                                          item: title, member: member)
        if report.matches(target) {
            navigation.open(.report)
        } else if report.hasEdits {
            replacingReport = target
        } else {
            showReport(target)
        }
    }

    private func showReport(_ next: ConnectedReportDraft) {
        reportFocus = nil
        lastSubmittedReceipt = nil
        report = next
        navigation.open(.report)
    }

    private var unsaved: Bool {
        report.hasEdits || squadEditor.changed || coaching.draft.needsDiscard || applicationDraft.hasEdits ||
            !model.drafts.unsentPeers(for: account.userID, excluding: []).isEmpty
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
private struct FirebaseApplicantForm: View {
    struct Draft {
        var name = ""
        var game = ""
        var statement = ""
        var hasEdits: Bool {
            [name, game, statement].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }

    }

    let model: FirebaseWorkspaceModel
    @Binding var draft: Draft
    @State private var checked = false
    @State private var application: ConnectedCase?
    private enum Field { case name, game, statement }
    @FocusState private var focus: Field?

    private var draftIssue: String? {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let game = draft.game.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.statement.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count > 1000 {
            return "Experience can have up to 1000 characters."
        }
        guard !name.isEmpty, !game.isEmpty, let uid = model.account.identity?.userID else { return nil }
        return PublicCoachFields.issue(name: name, game: game, applicant: uid)
    }

    private var canSubmit: Bool {
        model.account.identity != nil && draftIssue == nil &&
            [draft.name, draft.game, draft.statement].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        Section {
            if let application {
                StudioHeading(symbol: "checklist", eyebrow: "Your application",
                              title: ReviewStatus(rawValue: application.status)?.label ?? "Check status",
                              detail: nextStep(application.status))
            } else if checked {
                StudioHeading(symbol: "sportscourt", eyebrow: "Coach application", title: "Share your experience",
                              detail: "One application per account. A moderator will review these details.")
                TextField("Public gaming alias", text: $draft.name)
                    .focused($focus, equals: .name).submitLabel(.next).onSubmit { focus = .game }
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("application.name")
                TextField("Game", text: $draft.game)
                    .focused($focus, equals: .game).submitLabel(.next).onSubmit { focus = .statement }
                    .accessibilityIdentifier("application.game")
                Text("Only your alias and game become public if approved. Use a fictional alias without your real name or account ID.")
                    .font(.footnote).foregroundStyle(NexusTheme.secondary)
                TextField("Coaching experience", text: $draft.statement, axis: .vertical)
                    .lineLimit(3...8).focused($focus, equals: .statement)
                    .accessibilityIdentifier("application.experience")
                if let issue = draftIssue { NexusFeedback(message: issue, problem: true) }
                Text("Describe how you help players improve. Leave out private contact details.")
                    .font(.footnote).foregroundStyle(NexusTheme.secondary)
                Button("Submit application") { check(submit: true) }
                    .buttonStyle(StudioAction()).disabled(!canSubmit)
                    .accessibilityIdentifier("application.submit")
            }
            Button("Check my application", systemImage: "arrow.clockwise") { check() }
                .accessibilityIdentifier("application.check")
                .toolbar {
                    if focus != nil {
                        ToolbarItemGroup(placement: .keyboard) {
                            Spacer()
                            Button("Done") { focus = nil }.accessibilityIdentifier("application.keyboardDone")
                        }
                    }
                }
        }
        .task { if !checked { check() } }
        if let application { ConnectedCaseSummary(record: application) }
    }

    private func nextStep(_ status: String) -> String {
        switch status {
        case "approved": "Refresh to check whether coach access is ready."
        case "rejected": "Read the moderator’s reason in Review history."
        default: "Your details are with the review team. Check back for a decision."
        }
    }

    private func check(submit: Bool = false) {
        guard !model.busy, !submit || (checked && application == nil && canSubmit) else { return }
        focus = nil
        let proposed = draft
        model.perform {
            if submit {
                try await model.cases.apply(displayName: proposed.name, game: proposed.game, statement: proposed.statement)
                // A committed application must not prompt for a second submission
                // if reloading its receipt fails. Checking again is read-only.
                checked = false
            }
            let saved = try await model.cases.myApplication()
            guard !submit || saved != nil else { throw CaseServiceIssue.unavailable }
            application = saved
            checked = true
            guard let saved else { return nil }
            draft = Draft()
            if saved.status == "approved" {
                let fresh = try await model.account.refreshRoles()
                return fresh.isCoach ? "Your coach studio is ready." : "Approved. Coach access is being prepared. Check again shortly."
            }
            return submit ? "Application submitted." : nil
        }
    }
}

@MainActor
private struct FirebaseReportReceipts: View {
    @Environment(\.scenePhase) private var phase
    @State private var receiptNotice: String?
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
            if loaded && rows.isEmpty { Text("You haven’t submitted any reports.").foregroundStyle(NexusTheme.secondary) }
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
                        Text(row.id).font(.caption.monospaced())
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    }
                }.accessibilityIdentifier("receipt." + row.id)
            }
            if loading { ProgressView("Loading receipts") }
            if next != nil { Button("Older reports") { Task { await load(more: true) } }.disabled(loading) }
            Button("Refresh reports") { Task { await load(more: false) } }.disabled(loading)
        }
        .task { await load(more: false) }
        .studioSheet(item: $selected) { item in
            NavigationStack {
                Form {
                    if let receiptNotice { Text(receiptNotice).foregroundStyle(NexusTheme.secondary) }
                    ConnectedCaseSummary(record: selected?.id == item.id ? (selected ?? item) : item)
                }
                    .task(id: phase == .active) {
                        guard phase == .active else { return }
                        await observeReceipt(item)
                    }
                    .nexusReadingColumn()
                    .navigationTitle("Report receipt")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { selected = nil } } }
            }
        }
    }

    private func observeReceipt(_ original: ConnectedCase) async {
        receiptNotice = nil
        guard let viewer = model.identity?.userID, original.owner == viewer else { return }
        while !Task.isCancelled && phase == .active && selected?.id == original.id &&
                ["pending", "banRequested", "accountSuspensionRequested"].contains(selected?.status ?? "") {
            do {
                try await Task.sleep(for: .seconds(receiptNotice == nil ? 10 : 30))
                guard model.account.identity?.userID == viewer, selected?.id == original.id else { return }
                let current = try await model.cases.record(.reports, id: original.id)
                try Task.checkCancellation()
                guard phase == .active, current.owner == viewer, model.account.identity?.userID == viewer,
                      selected?.id == current.id else { return }
                if let index = rows.firstIndex(where: { $0.id == current.id }) { rows[index] = current }
                if selected != current { selected = current }
                receiptNotice = nil
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled, selected?.id == original.id,
                      model.account.identity?.userID == viewer else { return }
                receiptNotice = "Showing the last verified receipt. Reconnecting..."
            }
        }
    }

    private func load(more: Bool) async {
        guard !loading, !more || next != nil, let viewer = model.identity?.userID else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await model.cases.myReports(after: more ? next : nil)
            try Task.checkCancellation()
            guard model.account.identity?.userID == viewer else { return }
            rows = more ? rows + page.records : page.records
            next = page.next
            loaded = true
            problem = nil
        } catch is CancellationError { }
        catch IdentityIssue.signInAgain {
            if model.identity?.userID == viewer && model.account.identity?.userID == viewer { model.endSession() }
        }
        catch { problem = error.localizedDescription }
    }
}

@MainActor
private struct ReportedContentPreview: View {
    let model: FirebaseWorkspaceModel
    let item: ConnectedCase
    @Binding var verified: FirebaseCaseService.InspectedContent?
    @State private var source: FirebaseCaseService.InspectedContent?
    @State private var issue: String?
    @State private var muted = true
    @State private var attempt = 0

    var body: some View {
        Section("Original content") {
            if let source {
                switch source.evidence {
                case .comment(let text):
                    Label("Reported comment", systemImage: "text.bubble")
                    Text(text).textSelection(.enabled).onAppear { verified = source }
                case .clip(let title, let id):
                    Text(title).font(.headline)
                    UploadedClipPlayer(account: model.account, id: id, active: true, muted: $muted) { progressed in
                        if progressed { verified = source }
                    }
                    }
            } else if let issue {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(NexusTheme.danger)
                Button("Try again") { attempt += 1 }
            } else { ProgressView("Checking the original item") }
        }
        .task(id: attempt) {
            guard source == nil else { return }
            verified = nil
            issue = nil
            do {
                let evidence = try await model.cases.content(for: item)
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
            if showReviewer {
                LabeledContent("Reference", value: record.id)
            } else if record.collection == .reports {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Reference").font(.subheadline.weight(.semibold))
                    Text(record.id).font(.callout.monospaced()).textSelection(.enabled)
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("receipt.reference")
                }
            }
            if let uid = record.reportedUID {
                LabeledContent("Reported account ID") { Text(uid).textSelection(.enabled) }
            }
            LabeledContent(record.collection == .reports ? "Reason" : "Game", value: record.detail)
            VStack(alignment: .leading, spacing: 6) {
                Text(record.collection == .reports ? "Evidence" : "Coaching experience").font(.subheadline.weight(.semibold))
                Text(record.hasStatement ? record.evidence :
                     (record.collection == .reports ? "Evidence missing" : "No written experience provided."))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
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
                .accessibilityIdentifier("review.status")
            if let date = record.submittedAt { LabeledContent("Submitted", value: date.formatted()) }
            if let date = record.reviewedAt {
                if showReviewer { LabeledContent("Decision recorded") { ReviewTimestamp(date: date) } }
                else { LabeledContent("Decision recorded", value: date.formatted()) }
            }
            if let date = record.accountSuspensionEndsAt { LabeledContent("Account suspension ends", value: date.formatted()) }
            if let date = record.banAppliedAt { LabeledContent("Account access disabled", value: date.formatted()) }
            if let category = record.playerReason { LabeledContent("Player notice", value: category.rawValue) }
            if let note = record.reviewNote {
                LabeledContent(record.collection == .applications && record.status == "rejected" ? "Reason for rejection" : "Decision explanation", value: note)
            } else if record.collection == .reports && record.status == "dismissed" {
                Text("The report was closed without action. No separate explanation was shared.")
            }
            if showReviewer, let reviewer = record.reviewerUID {
                LabeledContent("Reviewer ID") { Text(reviewer).textSelection(.enabled) }
            }
        }
    }
}

/// Retain the filters in this account only. Reload permitted records on return.
private struct ReviewerFilters {
    var query = ""
    var status: ReviewStatus?
    var oldest = false
    var category = ConnectedCase.ReportFilter.all
}

@MainActor
private struct FirebaseReviewerQueue: View {
    @Environment(\.scenePhase) private var queueScene
    let model: FirebaseWorkspaceModel
    let reviewer: String
    let collection: CaseCollection
    @Binding var filters: ReviewerFilters
    private var query: String { filters.query }
    private var status: ReviewStatus? { filters.status }
    private var oldest: Bool { filters.oldest }
    private var filter: ConnectedCase.ReportFilter { filters.category }
    @State private var request = UUID()
    @State private var loading = false
    @State private var loadError: String?
    @State private var permanentConfirmation = ""
    @State private var staffDraft = ""
    @State private var inspected: FirebaseCaseService.InspectedContent?
    @State private var evidenceReload = 0
    private var evidenceReady: Bool { inspected != nil }
    @State private var uncertain = false
    @State private var lookupError: String?
    @State private var rows: [ConnectedCase] = []
    @State private var next: FirebaseCaseService.ReviewCursor?
    @State private var loaded = false
    @State private var selected: ConnectedCase?
    @State private var decision = ""
    @State private var note = ""
    private enum DecisionField: Hashable { case reason, context }
    @FocusState private var editingDecision: DecisionField?
    @State private var closing = false
    @State private var confirm = false
    @State private var confirmingApplication = false
    @State private var playerReason: PlayerDecisionReason?
    private var requiresReason: Bool { ["suspended","removed","accountSuspended"].contains(decision) }
    private var staffIssue: String? {
        ReviewStaffNote.issue(for: decision, explanation: note, context: staffDraft)
    }
    @State private var feedback = 0

    private var currentReviewer: Bool {
        model.identity?.userID == reviewer && model.identity?.isReviewer == true &&
            model.account.identity?.userID == reviewer && model.account.identity?.isReviewer == true
    }

    private var visible: [ConnectedCase] {
        guard currentReviewer else { return [] }
        let search = ReviewQuery(query)
        let catalog = Set(LocalHighlightRepository.catalog.map(\.id))
        return rows.filter { record in
            (collection == .applications || filter.includes(record, catalogIDs: catalog)) &&
                search.includes([record.id, record.displaySubject, record.detail,
                                 ReviewStatus(rawValue: record.status)?.label ?? record.status])
        }
    }

    private var filtersActive: Bool {
        !query.isEmpty || filter != .all || status != nil
    }

    private func controls(count: Int) -> some View {
        Section {
            TextField(collection == .reports ? "Search loaded cases" : "Search loaded applications", text: $filters.query)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .accessibilityIdentifier("review.search")
            VStack(alignment: .leading, spacing: 8) {
                if collection == .reports {
                    ReviewFilters(choices: ConnectedCase.ReportFilter.allCases, selection: $filters.category,
                                  title: { $0 == .voice ? "Voice lounges" : $0.rawValue },
                                  identifier: { "review.category." + $0.rawValue }, scope: "Category")
                }
                if collection == .reports {
                    // The extended enforcement history has long, distinct server states.
                    // Keep the whole set in a native menu instead of occupying the queue.
                    Picker("Status", selection: $filters.status) {
                        Text("All").tag(ReviewStatus?.none)
                            .accessibilityIdentifier("review.status.all")
                        ForEach(collection.statuses) { state in
                            Text(state.label).tag(Optional(state))
                                .accessibilityIdentifier("review.status." + state.rawValue)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("review.statusPicker")
                } else {
                    ReviewFilters(choices: [nil] + collection.statuses.map { Optional($0) }, selection: $filters.status,
                                  title: { $0?.label ?? "All" }, identifier: { "review.status." + ($0?.rawValue ?? "all") },
                                  scope: "Status")
                }
                Divider()
                ReviewQueueBar(count: "\(count) of \(rows.count) loaded", oldest: $filters.oldest,
                               active: filtersActive, clear: clear)
            }
        } header: {
            Text(collection == .reports ? "Reports" : "Coach applications").font(.headline)
        } footer: {
            if collection == .reports {
                Text("Choose Voice lounges for participant reports. Clips also includes comments.")
            }
        }
        .disabled(loading || model.busy)
    }

    private func results(_ matches: [ConnectedCase]) -> some View {
        Section {
            if loading || (!loaded && loadError == nil) {
                ProgressView("Checking reviewer access and records")
            } else if let loadError {
                NexusFeedback(message: loadError, problem: true)
                Button("Retry") { load(more: false) }.accessibilityIdentifier("review.retry")
            } else if loaded && matches.isEmpty {
                ContentUnavailableView {
                    Label(filtersActive ? "No matching records" : "Queue is empty", systemImage: "tray")
                } description: {
                    Text(next != nil ? "More records are available to search." :
                        (filtersActive ? "Try another search or clear your filters." : "New submissions will appear here."))
                } actions: {
                    if filtersActive { Button("Clear filters", action: clear) }
                }
            }
            ForEach(matches) { item in
                Button { open(item) } label: {
                    HStack {
                        ReviewRecordRow(title: collection == .reports ? item.detail : item.displaySubject,
                                        context: collection == .reports ? item.displaySubject : item.detail,
                                        reference: String(item.id.prefix(8)),
                                        status: ReviewStatus(rawValue: item.status)?.label ?? item.status,
                                        date: item.submittedAt)
                        Image(systemName: "chevron.forward").font(.caption).foregroundStyle(NexusTheme.secondary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(.rect).accessibilityElement(children: .combine)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("review.item." + item.id)
            }
            if next != nil {
                Button("Load more records") { load(more: true) }.accessibilityIdentifier("review.more")
            }
            if loaded { Button("Refresh queue") { load(more: false) }.accessibilityIdentifier("review.refresh") }
        }
        .disabled(loading || model.busy)
    }

    private struct Scope: Equatable {
        let status: ReviewStatus?
        let oldest: Bool
    }

    var body: some View {
        if currentReviewer {
            let matches = visible
            controls(count: matches.count)
                .listRowBackground(NexusTheme.surface)
            // Exactly one presenter. A Group distributes its modifiers across
            // both sections, which can open two copies of the same case.
            results(matches)
                .listRowBackground(NexusTheme.surface)
                .onAppear { if !loaded && !loading && loadError == nil { load(more: false) } }
                .task(id: queueScene == .active) {
                    if queueScene == .active { await followQueue() }
                }
                .onChange(of: Scope(status: status, oldest: oldest)) { _, _ in load(more: false) }
                .sensoryFeedback(.success, trigger: feedback)
                .studioSheet(item: $selected) { original in
                    // A server reservation changes the revision without changing
                    // this sheet's identity. Always display the latest record.
                    if let current = selected, current.id == original.id {
                        reviewSheet(current).id(current.version)
                    }
                }
        } else {
            NexusFeedback(message: "Reviewer access ended. Sign in again to check your permissions.", problem: true)
                .onAppear { clearSession() }
        }
    }

    // Check only the leading record in an idle, newest-first queue. Never
    // replace an open decision, typed search or extended pagination.
    private var canFollow: Bool {
        currentReviewer && queueScene == .active && selected == nil && !loading && loaded &&
        !model.busy && !oldest && query.isEmpty && filter == .all && rows.count <= 25
    }

    private func followQueue() async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(12))
                guard canFollow else { continue }
                let token = request
                let page = try await model.cases.reviewQueue(collection, status: status,
                                                             pageSize: 1, oldestFirst: false)
                try Task.checkCancellation()
                guard token == request, canFollow else { continue }
                if page.records.first != rows.first { load(more: false) }
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled, canFollow else { continue }
                // Use the regular reload path, which disables stale controls
                // and presents Retry when the connection cannot be restored.
                load(more: false)
            }
        }
    }

    private func reviewSheet(_ item: ConnectedCase) -> some View {
        NavigationStack {
            Form {
                if model.busy { ProgressView("Checking the decision") }
                if uncertain {
                    Section {
                        NexusFeedback(message: lookupError ?? "Check the latest outcome before retrying.", problem: true)
                        Button("Check recorded outcome") { reconcile(item) }
                            .accessibilityIdentifier("review.reconcile")
                    }
                }
                if model.failed, let message = model.notice {
                    Label(message, systemImage: "exclamationmark.circle").foregroundStyle(NexusTheme.danger)
                }
                ConnectedCaseSummary(record: item, showReviewer: true)
                if currentReviewer, item.reviewerUID != nil, item.owner != reviewer, item.reportedUID != reviewer {
                    StaffReviewContext(model: model, item: item).id(item.version)
                }
                if item.status == "pending" && item.decisions(for: reviewer).isEmpty {
                    Label("Another moderator must review this submission.", systemImage: "person.2")
                }
                if currentReviewer && !uncertain && !item.decisions(for: reviewer).isEmpty {
                    if item.removalPath != nil {
                        ReportedContentPreview(model: model, item: item, verified: $inspected)
                            .id(item.version + ":" + String(evidenceReload))
                    }
                    decisionEditor(item)
                }
            }
            .nexusReadingColumn()
            .disabled(model.busy)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaPadding(.bottom, 12)
            .navigationTitle(item.collection == .reports ? "Review report" : "Review application")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        editingDecision = nil
                        if hasEdits(item) { closing = true }
                        else { closeReview() }
                    }.disabled(model.busy).accessibilityIdentifier("review.close")
                }
                if editingDecision != nil {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") { editingDecision = nil }.accessibilityIdentifier("review.dismissKeyboard")
                    }
                }
            }
        }
        .interactiveDismissDisabled(model.busy || hasEdits(item) || uncertain)
        .sheet(isPresented: $confirmingApplication) {
            if currentReviewer, item.collection == .applications, selected?.id == item.id,
               selected?.version == item.version, let accepted = ReviewQuery.reason(note) {
                CoachDecisionSheet(applicant: item.displaySubject, reference: item.id,
                                   approving: decision == "approved", reason: accepted,
                                   detail: applicationNotice,
                                   cancel: { confirmingApplication = false },
                                   submit: {
                                       guard confirmingApplication else { return }
                                       confirmingApplication = false
                                       save(item)
                                   })
            }
        }
        .alert("Discard this decision draft?", isPresented: $closing) {
            Button("Discard draft", role: .destructive) { closeReview() }
            Button("Keep editing", role: .cancel) {}
        } message: {
            Text("Your reason and staff notes haven’t been sent.")
        }
    }

    private var applicationNotice: String {
        let effect = decision == "approved"
            ? "The applicant sees this reason. After verification, only the alias and game from this application are published."
            : "The applicant will see this rejection reason."
        return staffDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? effect : effect + " Includes separate reviewer-only context."
    }

    @ViewBuilder private var staffFields: some View {
        TextField("For other reviewers only", text: $staffDraft, axis: .vertical)
            .lineLimit(2...6).privacySensitive()
            .focused($editingDecision, equals: .context)
            .accessibilityIdentifier("review.context")
        Text("Never included in receipts. Omit personal details. This cannot be edited after confirmation.")
            .font(.footnote).foregroundStyle(NexusTheme.secondary)
        Text("\(staffDraft.unicodeScalars.count) / 500")
            .font(.caption.monospacedDigit())
            .foregroundStyle(staffDraft.unicodeScalars.count > 500 ? NexusTheme.danger : NexusTheme.secondary)
    }

    private func decisionEditor(_ item: ConnectedCase) -> some View {
        Section("Decision") {
            let publicationIssue = decision == "approved" ? PublicCoachFields.issue(
                name: item.subject, game: item.detail, applicant: item.owner, reviewer: reviewer
            ) : nil
            Picker("Outcome", selection: $decision) {
                if item.suspensionRequestedAt == nil { Text("Choose a decision").tag("") }
                ForEach(item.decisions(for: reviewer), id: \.self) { outcome in
                    Text(outcome == "removed" ? "Remove reported content" : (ReviewStatus(rawValue: outcome)?.label ?? outcome)).tag(outcome)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("review.outcome")
            .onChange(of: decision) { old, new in
                // A private player warning must never become the reporter’s receipt text.
                if old == "warned" || new == "warned" { note = "" }
                if item.suspensionRequestedAt == nil { playerReason = nil }
            }
            if decision == "approved" {
                if let publicationIssue {
                    NexusFeedback(message: publicationIssue, problem: true)
                } else {
                    Text("Only the alias and game will be published. Check both for personal or contact details before approving.")
                        .font(.footnote).foregroundStyle(NexusTheme.secondary)
                }
            }
            if requiresReason && item.suspensionRequestedAt == nil {
                Picker("Reason shown to the player", selection: $playerReason) {
                    Text("Choose a reason").tag(PlayerDecisionReason?.none)
                    ForEach(PlayerDecisionReason.allCases, id: \.self) { value in
                        Text(value.rawValue).tag(Optional(value))
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("review.playerReason")
            }
            TextField(decision == "warned" ? "Private warning message for the player"
                      : item.collection == .applications ? "Explanation for the applicant" : "Explanation for the reporter",
                      text: $note, axis: .vertical).lineLimit(2...5)
                .disabled(item.suspensionRequestedAt != nil)
                .focused($editingDecision, equals: .reason)
                .accessibilityIdentifier("review.reason")
            VStack(alignment: .leading, spacing: 8) {
                if item.suspensionRequestedAt == nil { ReviewReasonHelp(reason: ReviewReason(note)) }
                Text(audienceHint(item)).font(.footnote).foregroundStyle(NexusTheme.secondary)
            }
            if item.suspensionRequestedAt == nil {
                if ReviewStaffNote.required(for: decision) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Staff context · required", systemImage: "lock.fill")
                            .font(.subheadline.weight(.semibold))
                        staffFields
                        if let staffIssue {
                            NexusFeedback(message: staffIssue, problem: !staffDraft.isEmpty,
                                          symbol: staffDraft.isEmpty ? "info.circle" : "exclamationmark.circle.fill")
                                .accessibilityIdentifier("review.context.issue")
                        }
                    }
                } else {
                    DisclosureGroup("Staff context · optional") { staffFields }
                }
            }
            if decision == "removed" && !evidenceReady {
                Text("Inspect the original comment or play the clip before removal.")
                    .foregroundStyle(NexusTheme.gold)
            }
            Button(item.suspensionRequestedAt == nil ? "Review decision" : "Finish lounge suspension") {
                editingDecision = nil
                permanentConfirmation = ""
                if item.collection == .applications { confirmingApplication = true }
                else { confirm = true }
            }
            .accessibilityIdentifier("review.decision")
            .disabled(!item.decisions(for: reviewer).contains(decision) ||
                      (item.suspensionRequestedAt == nil && ReviewQuery.reason(note) == nil) ||
                      (decision == "removed" && !evidenceReady) ||
                      publicationIssue != nil || staffIssue != nil || staffDraft.unicodeScalars.count > 500 ||
                      (requiresReason && item.suspensionRequestedAt == nil && playerReason == nil))
            .alert(confirmationTitle, isPresented: $confirm) {
                if decision == "banned" {
                    TextField("Type BAN to confirm", text: $permanentConfirmation)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .accessibilityIdentifier("review.permanentPhrase")
                }
                Button(decision == "banned" ? "Permanently ban" : "Confirm decision",
                       role: decision == "approved" || decision == "dismissed" ? nil : .destructive) {
                    save(item)
                }
                .disabled(decision == "banned" && permanentConfirmation != "BAN")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(confirmationBody(item))
            }
        }
    }

    private func hasEdits(_ item: ConnectedCase) -> Bool {
        !uncertain && item.status == "pending" && item.suspensionRequestedAt == nil &&
            (!note.isEmpty || !staffDraft.isEmpty || !decision.isEmpty || playerReason != nil)
    }

    private func closeReview() {
        selected = nil
        inspected = nil
        staffDraft = ""
        note = ""
        permanentConfirmation = ""
        // If a write lost its reply, never let the cached case be tried again.
        if uncertain {
            uncertain = false
            load(more: false)
        }
    }

    private func audienceHint(_ item: ConnectedCase) -> String {
        if item.collection == .applications { return "The applicant sees this message. Explain any rejection clearly." }
        if decision == "warned" { return "This warning goes to the player. The reporter receives a decision receipt." }
        return "The reporter sees your decision note. Leave out private details about others."
    }

    private func confirmationBody(_ item: ConnectedCase) -> String {
        var lines = [item.displaySubject, item.id]
        if let uid = item.reportedUID { lines.append("Account ending in " + uid.suffix(6)) }
        if requiresReason, let playerReason { lines.append(playerReason.rawValue) }
        switch decision {
        case "banned": lines.append("This requests permanent enforcement. Type BAN to confirm.")
        case "accountSuspended": lines.append("Access changes only after trusted enforcement.")
        case "dismissed": lines.append("Close the case without restricting the player.")
        case "warned": lines.append("Only the player receives the warning. No suspension.")
        case "approved": lines.append("Verified status becomes available after the trusted role update.")
        case "rejected": lines.append("The applicant will see your explanation.")
        case "removed": lines.append("The reported item will no longer be available to players.")
        case "suspended": lines.append("This affects every lounge. Squad seats are separate.")
        default: lines.append("Record the decision without automatically restricting an account.")
        }
        lines.append(ReviewReason(note).trimmed)
        if !staffDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("Includes separate reviewer-only context.")
        }
        return lines.joined(separator: "\n")
    }

    private var confirmationTitle: String {
        switch decision {
        case "banned": "Permanently ban this account from NEXUS? This disables sign-in and access to connected services."
        case "accountSuspended": "Suspend this player's access to all connected NEXUS features for seven days?"
        case "suspended": "Confirm the seven-day lounge suspension for this reported account?"
        case "removed": "Remove this content for everyone?"
        case "rejected": "Reject this coach application?"
        case "approved": "Approve this coach application?"
        default: "Record \(ReviewStatus(rawValue: decision)?.label ?? decision) as the final outcome?"
        }
    }

    private func clear() {
        filters = ReviewerFilters()
    }

    private func clearSession() {
        request = UUID()
        loading = false
        loadError = nil
        rows = []
        next = nil
        loaded = false
        selected = nil
        inspected = nil
        staffDraft = ""
        note = ""
        decision = ""
        playerReason = nil
        permanentConfirmation = ""
        uncertain = false
        clear()
    }

    private func open(_ item: ConnectedCase) {
        guard !model.busy, currentReviewer, !loading else { return }
        model.clearMessage()
        prepare(item)
    }

    private func prepare(_ item: ConnectedCase) {
        closing = false
        selected = item
        uncertain = false
        lookupError = nil
        inspected = nil
        decision = item.suspensionRequestedAt == nil ? "" : "suspended"
        playerReason = item.playerReason
        confirm = false
        confirmingApplication = false
        permanentConfirmation = ""
        staffDraft = ""
        note = item.suspensionRequestedAt == nil ? "" : (item.reviewNote ?? "")
    }

    private func load(more: Bool) {
        guard currentReviewer else { clearSession(); return }
        if more && (next == nil || loading) { return }
        let token = UUID()
        let cursor = more ? next : nil
        let scope = Scope(status: status, oldest: oldest)
        request = token
        loading = true
        loadError = nil
        if !more { rows = []; next = nil; loaded = false }
        Task { @MainActor in
            defer { if request == token { loading = false } }
            do {
                let page = try await model.cases.reviewQueue(collection, status: scope.status,
                                                              after: cursor, oldestFirst: scope.oldest)
                guard request == token, currentReviewer, scope == Scope(status: status, oldest: oldest) else { return }
                let seen = Set(rows.map(\.id))
                rows.append(contentsOf: page.records.filter { !seen.contains($0.id) })
                loaded = true
                next = page.next
            } catch {
                guard request == token else { return }
                // A failed check cannot leave active controls on cached records.
                rows = []; next = nil; selected = nil; loaded = false
                loadError = error.localizedDescription
                if case IdentityIssue.signInAgain = error, currentReviewer { model.endSession() }
            }
        }
    }

    private func incorporate(_ latest: ConnectedCase) {
        if let index = rows.firstIndex(where: { $0.id == latest.id }) {
            if status == nil || status?.rawValue == latest.status { rows[index] = latest }
            else { rows.remove(at: index) }
        }
    }

    private func reconcile(_ item: ConnectedCase) {
        guard currentReviewer else { clearSession(); return }
        model.perform {
            let current = try await model.cases.record(item.collection, id: item.id)
            guard currentReviewer else { clearSession(); return nil }
            return try resolve(current, replacing: item)
        }
    }

    /// A fresh read is authoritative even if the original write lost its reply.
    /// Do not present another reviewer's action as our own success.
    private func resolve(_ current: ConnectedCase, replacing item: ConnectedCase) throws -> String? {
        let result: ConnectedCase.DecisionReadback
        do {
            result = try current.readback(after: item, reviewer: reviewer, requested: decision)
        } catch {
            uncertain = true
            lookupError = "The latest record couldn’t be matched to this case. Check again before deciding."
            throw error
        }
        incorporate(current)
        switch result {
        case .recorded, .otherReviewer, .otherDecision:
            uncertain = false
            closeReview()
            let title = ReviewStatus(rawValue: current.status)?.label ?? current.status
            if result == .otherReviewer {
                throw CaseServiceIssue.invalidInput("Another reviewer recorded \(title). The queue has been updated.")
            }
            if result == .otherDecision {
                throw CaseServiceIssue.invalidInput("The recorded outcome differs from your request. Current outcome is \(title).")
            }
            return "Recorded outcome: " + title
        case .unchanged:
            uncertain = false
            lookupError = nil
            throw CaseServiceIssue.invalidInput("The case is still pending. Check the evidence and try again.")
        case .changed, .resumeSuspension:
            prepare(current)
            throw CaseServiceIssue.invalidInput(result == .resumeSuspension
                ? "The suspension is awaiting confirmation. Use Finish lounge suspension to retry."
                : "The submission changed. Check it again before deciding.")
        }
    }

    private func save(_ item: ConnectedCase) {
        guard currentReviewer, !uncertain, !model.busy, selected?.id == item.id, selected?.version == item.version,
              decision != "banned" || permanentConfirmation == "BAN",
              decision != "removed" || evidenceReady else { return }
        model.perform {
            if let staffIssue { throw CaseServiceIssue.invalidInput(staffIssue) }
            guard item.decisions(for: reviewer).contains(decision),
                  item.suspensionRequestedAt != nil || ReviewQuery.reason(note) != nil,
                  !requiresReason || item.suspensionRequestedAt != nil || playerReason != nil else {
                throw CaseServiceIssue.invalidInput("Check the decision and reason.")
            }
            let outcome: String
            do {
                outcome = try await model.cases.review(item, decision: decision, note: note,
                                                       playerReason: requiresReason ? playerReason : nil,
                                                       staffContext: staffDraft,
                                                       inspected: decision == "removed" ? inspected : nil)
            } catch {
                guard currentReviewer else { clearSession(); return nil }
                if decision == "removed" { inspected = nil; evidenceReload += 1 }
                if case CaseServiceIssue.denied = error {
                    clearSession()
                    loadError = CaseServiceIssue.denied.localizedDescription
                    throw error
                }
                guard let current = try? await model.cases.record(item.collection, id: item.id), currentReviewer else {
                    uncertain = true
                    lookupError = "The server outcome is unknown. Reconnect and check it before deciding again."
                    throw error
                }
                return try resolve(current, replacing: item)
            }
            guard currentReviewer else { clearSession(); return nil }
            selected = nil
            inspected = nil
            staffDraft = ""
            note = ""
            feedback += 1
            if let current = try? await model.cases.record(item.collection, id: item.id), currentReviewer {
                incorporate(current)
                if let event = current.serverAction, !model.account.configuration.isEmulator {
                    let confirmed = try? await model.account.synchronize(event, reference: current.id)
                    guard currentReviewer else { clearSession(); return nil }
                    if confirmed != true {
                        return "Review saved. Open the reviewed item to retry the pending action."
                    }
                    if let verified = try? await model.cases.record(item.collection, id: item.id), currentReviewer {
                        incorporate(verified)
                        return event == .coach ? "Coach access and directory confirmed." :
                            (ReviewStatus(rawValue: verified.status)?.label ?? "Decision applied.")
                    }
                    return "Action processed. Refresh to check the updated record."
                }
            } else {
                rows.removeAll { $0.id == item.id }
                loadError = "Decision saved. Refresh to see the current history."
            }
            return "Recorded outcome: " + (ReviewStatus(rawValue: outcome)?.label ?? outcome)
        }
    }
}

private extension ConnectedCase {
    var serverAction: FirebaseIdentityService.FollowUp? {
        if collection == .applications && status == "approved" { return .coach }
        if collection == .reports && ["banRequested", "accountSuspensionRequested"].contains(status) { return .report }
        return nil
    }
}

private struct StaffReviewContext: View {
    let model: FirebaseWorkspaceModel
    let item: ConnectedCase
    @State private var text: String?
    @State private var problem: String?
    @State private var loading = false
    @State private var attempt = 0

    var body: some View {
        Section("Reviewer access only") {
            if let event = item.serverAction, !model.account.configuration.isEmulator,
               let active = model.identity, active.isReviewer, active.userID == item.reviewerUID {
                Button(event == .coach ? "Check coach publication" : "Retry enforcement") {
                    model.perform {
                        let confirmed = try await model.account.synchronize(event, reference: item.id)
                        guard model.identity == active else { return nil }
                        return confirmed ? "Action confirmed. Refresh the queue." : "Still pending. Check again later."
                    }
                }
                .accessibilityIdentifier("review.reconcile")
            }
            if loading {
                ProgressView("Checking staff context")
            } else if let problem {
                NexusFeedback(message: problem, problem: true)
                Button("Check again") { attempt += 1 }
            } else if let text {
                Text(text).privacySensitive().accessibilityIdentifier("review.privateContext")
            } else {
                Button("Check for staff context") { attempt += 1 }
                    .accessibilityIdentifier("review.fetchContext")
            }
        }
        .task(id: attempt) {
            guard attempt > 0, model.identity?.isReviewer == true else { return }
            loading = true
            defer { loading = false }
            do {
                let detail = try await model.cases.staffContext(for: item)
                try Task.checkCancellation()
                guard model.identity?.isReviewer == true else { return }
                text = detail ?? "No staff context recorded."
                problem = nil
            } catch is CancellationError { }
            catch IdentityIssue.signInAgain { model.endSession() }
            catch { text = nil; problem = error.localizedDescription }
        }
    }
}
