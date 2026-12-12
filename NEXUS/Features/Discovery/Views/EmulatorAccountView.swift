import SwiftUI

@MainActor
struct EmulatorAccountView: View {
    private enum Action: String, CaseIterable { case login = "Sign in", register = "Register", reset = "Reset" }
    @State private var service = EmulatorIdentityService()
    @State private var action = Action.login
    @State private var email = ""
    @State private var password = ""
    @State private var identity: ExternalIdentity?
    @State private var notice: String?
    @State private var request: Task<Void, Never>?

    var body: some View {
        Form {
            if let identity {
                Section("Emulator account") {
                    LabeledContent("User ID", value: identity.userID)
                    Button("Sign out") { service.signOut(); self.identity = nil; notice = nil }
                }
            } else {
                Section {
                    Picker("Action", selection: $action) {
                        ForEach(Action.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    TextField("Test email", text: $email)
                        .textInputAutocapitalization(.never).keyboardType(.emailAddress).autocorrectionDisabled()
                    if action != .reset { SecureField("Test password", text: $password) }
                    Button(action == .reset ? "Request local reset" : action.rawValue) { submit() }
                        .disabled(email.isEmpty || (action != .reset && password.isEmpty))
                } footer: {
                    Text("Uses the Firebase Auth emulator at 127.0.0.1:9099. Use test credentials. This identity has no role in the offline demo.")
                }
            }
            if let notice { Text(notice).accessibilityAddTraits(.isStaticText) }
            if request != nil { ProgressView("Contacting emulator") }
        }
        .disabled(request != nil)
        .navigationTitle("Local Auth emulator")
        .onDisappear { request?.cancel(); request = nil; password = ""; service.signOut(); identity = nil }
    }

    private func submit() {
        guard request == nil else { return }
        notice = nil
        let input = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = password
        password = ""
        request = Task { @MainActor in
            defer { request = nil }
            do {
                switch action {
                case .login: identity = try await service.signIn(email: input, password: secret)
                case .register: identity = try await service.register(email: input, password: secret)
                case .reset:
                    try await service.requestPasswordReset(email: input)
                    notice = "For an eligible account, the local emulator exposes a reset link in its console."
                }
            } catch is CancellationError { }
            catch { notice = error.localizedDescription }
        }
    }
}
