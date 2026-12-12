import Foundation
import SwiftUI

@MainActor
struct DemoAccessView: View {
    let model: DemoSessionViewModel
    @State private var mode: DemoAccessMode = .login
    @State private var selectedRole: DemoRole = .player
    @State private var email = ""
    @State private var password = ""
    @State private var confirmation = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                NexusBrandHeader()
                Text(mode == .login ? "Welcome back" : "Join the demo")
                    .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text("Explore a local demo identity. Use fictional details. People choosing the same role on this device share its demo data.")
                    .foregroundStyle(NexusTheme.secondary)
                Picker("Access mode", selection: $mode) {
                    ForEach(DemoAccessMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                NexusCard {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Demo role").font(.headline)
                        DemoRoleChoices(selection: selectedRole) { role in
                            selectedRole = role
                            model.message = nil
                        }
                        if selectedRole == .admin {
                            Text("Admin opens fictional moderation queues. Choosing it grants no real permissions.")
                                .font(.footnote).foregroundStyle(NexusTheme.secondary)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Sample email").font(.subheadline.bold())
                            TextField("player@example.com", text: $email)
                                .keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .accessibilityLabel("Sample email").demoFieldStyle()
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Sample password").font(.subheadline.bold())
                            SecureField("Enter a sample password", text: $password)
                                .accessibilityLabel("Sample password").demoFieldStyle()
                            Text("Use 8–128 characters, including a number.")
                                .font(.footnote).foregroundStyle(NexusTheme.secondary)
                        }
                        if mode == .register {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Confirm sample password").font(.subheadline.bold())
                                SecureField("Re-enter the sample password", text: $confirmation)
                                    .accessibilityLabel("Confirm sample password").demoFieldStyle()
                            }
                        }
                        Button("Fill sample details") {
                            email = "\(selectedRole.rawValue)@example.com"
                            password = "7" + UUID().uuidString.prefix(11)
                            confirmation = mode == .register ? password : ""
                            model.message = nil
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .accessibilityIdentifier("demo.fill")
                        if let message = model.message {
                            Label(message, systemImage: "exclamationmark.circle")
                                .font(.callout).foregroundStyle(NexusTheme.danger)
                        }
                        Button {
                            if model.enter(
                                mode: mode, email: email, password: password,
                                confirmation: confirmation, selectedRole: selectedRole
                            ) {
                                password = ""
                                confirmation = ""
                                email = ""
                            }
                        } label: {
                            Text(mode == .login ? "Sign in to demo" : "Register for demo")
                                .font(.headline).foregroundStyle(NexusTheme.onAccent)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(NexusTheme.accent)
                        .controlSize(.large)
                        .accessibilityIdentifier("demo.enter")
                    }
                }
                Text("Sample credentials stay in this form. Both paths open the selected local persona.")
                    .font(.footnote).foregroundStyle(NexusTheme.secondary)
            }
            .padding().frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(NexusTheme.background)
        .foregroundStyle(NexusTheme.text)
        .onChange(of: mode) { _, _ in
            model.message = nil
            confirmation = ""
        }
    }
}

struct DemoRoleChoices: View {
    let selection: DemoRole
    let select: (DemoRole) -> Void

    var body: some View {
        VStack(spacing: 6) {
            ForEach(DemoRole.allCases) { role in
                let isSelected = selection == role
                Button {
                    select(role)
                } label: {
                    HStack {
                        Text(role.title).font(.body.weight(.medium))
                        Spacer()
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isSelected ? NexusTheme.accent : NexusTheme.secondary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .background(NexusTheme.raised, in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("demo.role." + role.rawValue)
            }
        }
    }
}

private extension View {
    func demoFieldStyle() -> some View {
        padding(12)
            .background(NexusTheme.raised, in: RoundedRectangle(cornerRadius: 10))
    }
}
