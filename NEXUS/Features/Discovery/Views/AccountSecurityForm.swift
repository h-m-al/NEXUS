import Foundation
import SwiftUI

@MainActor
struct AccountSecurityForm: View {
    let model: FirebaseWorkspaceModel
    @State private var draft = AccountEntryDraft()
    @State private var current = ""
    @State private var changing = false
    @State private var busy = false
    @State private var notice: String?
    @State private var issue: String?
    @State private var confirm = false
    @State private var removing = false
    @State private var phrase = ""
    @State private var confirmingRemoval = false
    private var canRemove: Bool {
        !changing && !current.isEmpty && phrase == "DELETE" &&
        FirebaseAccountSecurity.canRemove(draft.address, configuration: model.account.configuration)
    }
    @FocusState private var focus: Field?
    @Environment(\.scenePhase) private var phase
    private enum Field { case email, current, new, confirmation, deletion }

    var body: some View {
        Form {
            Section {
                StudioHeading(symbol: "lock.shield.fill", eyebrow: "Only you",
                    title: "Protect your account", detail: "Confirm your identity for email and password changes.")
            }.listRowBackground(NexusTheme.surface)
            Section {
                TextField("Account email", text: $draft.email)
                    .keyboardType(.emailAddress).textContentType(.username)
                    .privacySensitive().accessibilityIdentifier("account.confirm.email")
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focus, equals: .email)
                    .submitLabel(.next).onSubmit { focus = .current }
                SecureField("Current password", text: $current)
                    .textContentType(.password).focused($focus, equals: .current)
                    .privacySensitive().accessibilityIdentifier("account.confirm.password")
                    .submitLabel(changing ? .next : .done)
                    .onSubmit { focus = changing ? .new : nil }
            } header: { Text("Confirm your identity") } footer: {
                Text("Use the account you signed in with. Enter your current password for each check or change.")
            }
            if let issue { Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(NexusTheme.danger) }
            if let notice { Label(notice, systemImage: "info.circle").foregroundStyle(NexusTheme.secondary) }
            if busy { ProgressView("Checking your account") }
            Section {
                Button("Send verification link", systemImage: "envelope") { submit(.sendVerification) }
                Button("Check verification", systemImage: "checkmark.seal") { submit(.check) }
            } header: { Text("Email address") } footer: {
                Text("Open the verification link first. Then check again here. Verification does not change your role.")
            }
            .disabled(!draft.validAddress || current.isEmpty || changing)
            Section {
                Toggle("Change password", isOn: $changing)
                if changing {
                    SecureField("New password", text: $draft.password)
                        .textContentType(.newPassword).privacySensitive().focused($focus, equals: .new)
                        .submitLabel(.next).onSubmit { focus = .confirmation }
                    SecureField("Repeat new password", text: $draft.confirmation)
                        .textContentType(.newPassword).privacySensitive().focused($focus, equals: .confirmation)
                        .submitLabel(.done).onSubmit { focus = nil }
                    if !draft.confirmation.isEmpty, let problem = draft.issue { Text(problem).font(.footnote) }
                    Button("Update password") { focus = nil; confirm = true }
                        .buttonStyle(StudioAction()).accessibilityIdentifier("account.password.update")
                        .disabled(current.isEmpty || draft.issue != nil || current == draft.password)
                }
            } footer: {
                if changing { Text("Choose a different password with at least 6 characters. You’ll sign in again after saving.") }
            }
            if model.account.configuration == .emulator {
                Section {
                    DisclosureGroup("Delete test account", isExpanded: $removing) {
                        Text("Only disposable addresses starting with remove- and 8–60 letters, digits or hyphens at example.test qualify. Seed accounts are protected.")
                        Text("This ends access, releases seats, cancels future sessions and removes your profile, uploads and sent messages. Other people keep their own messages and a limited session history. Safety reports and restrictions are retained in this emulator.")
                            .font(.subheadline).foregroundStyle(NexusTheme.secondary)
                        TextField("Type DELETE", text: $phrase).autocorrectionDisabled()
                            .textInputAutocapitalization(.characters)
                        .focused($focus, equals: .deletion).submitLabel(.done).onSubmit { focus = nil }
                            .accessibilityIdentifier("account.remove.phrase")
                        Button("Delete test account", role: .destructive) {
                            focus = nil
                            confirmingRemoval = true
                        }
                        .disabled(!canRemove)
                        .accessibilityIdentifier("account.remove.review")
                    }
                    .accessibilityIdentifier("account.remove.options")
                } header: { Text("Local emulator only") } footer: {
                    Text("Confirm your email and password above. Only delete a test account you created for this rehearsal.")
                }
                .disabled(changing)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(busy)
        .nexusReadingColumn()
        .navigationTitle("Account security")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(busy)
        .muteForPrivateTask()
        .toolbar {
            if focus != nil {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focus = nil }.accessibilityIdentifier("account.keyboardDone")
                }
            }
        }
        .onChange(of: changing) { _, value in
            focus = nil
            draft.select(value ? .register : .login)
            notice = nil
            issue = nil
        }
        .onChange(of: draft.email) { _, _ in notice = nil; issue = nil; phrase = "" }
        .onChange(of: removing) { _, _ in phrase = "" }
        .onChange(of: phase) { _, value in if value == .background { clear() } }
        .onDisappear { clear() }
        .alert("Permanently delete this test account?", isPresented: $confirmingRemoval) {
            Button("Delete and sign out", role: .destructive) {
                guard canRemove else { return }
                submit(.removeEmulatorAccount)
            }
            Button("Keep account", role: .cancel) { phrase = "" }
        } message: { Text("This cannot be undone. Local cleanup can continue after sign-out.") }
        .alert("Change password and sign out?", isPresented: $confirm) {
            Button("Change password") {
                guard changing, draft.issue == nil else { return }
                submit(.changePassword(draft.password))
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Use your new password the next time you sign in.") }
    }

    private func clear() {
        current = ""
        draft.clearSecret()
        confirm = false
        phrase = ""
        confirmingRemoval = false
    }

    private func submit(_ action: FirebaseAccountSecurity.Action) {
        guard !busy, draft.validAddress, !current.isEmpty, let owner = model.account.identity?.userID else { return }
        focus = nil
        let password = current, address = draft.address
        clear()
        issue = nil
        notice = nil
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let result = try await FirebaseAccountSecurity(account: model.account)
                    .perform(action, email: address, password: password)
                switch result {
                case .verified: notice = "Firebase confirmed your email address."
                case .unverified: notice = "This address hasn’t been verified yet."
                case .linkRequested:
                    notice = model.account.configuration.isEmulator
                        ? "Open the local verification link shown by the Auth emulator on this Mac."
                        : "Check your inbox for a verification link."
                case .passwordChanged: model.acknowledgePasswordChange()
                case .removed, .removalPending:
                    let config = model.account.configuration
                    var cleaned = true
                    UserDefaults.standard.removeObject(forKey: "nexus.rooms." + config.projectID + "." + owner)
                    do {
                        let file = try ConnectedCoachLibrary.storageURL(configuration: config, uid: owner)
                        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                    } catch { cleaned = false }
                    model.acknowledgeRemoval(completed: result == .removed, localFilesRemoved: cleaned)
                }
            } catch is CancellationError { }
            catch { issue = error.localizedDescription }
        }
    }
}
