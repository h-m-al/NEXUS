import Foundation
import SwiftUI

@MainActor
struct DemoAccessView: View {
    let model: DemoSessionViewModel
    @State private var mode: DemoAccessMode = .login
    @State private var selectedRole: DemoRole = .player
    private enum Field: Hashable { case email, password, confirmation }
    @FocusState private var focus: Field?
    @Environment(\.scenePhase) private var phase
    @State private var email = ""
    @State private var password = ""
    @State private var confirmation = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                NexusBrandHeader()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Try NEXUS offline").font(.title.bold()).accessibilityAddTraits(.isHeader)
                    Text("Choose a role, then tap Fill sample details.")
                        .foregroundStyle(NexusTheme.secondary)
                }
                Picker("Access mode", selection: $mode) {
                    ForEach(DemoAccessMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .nexusSelection()
                NexusCard {
                    VStack(alignment: .leading, spacing: 14) {
                        DemoRoleChoices(selection: selectedRole) { role in
                            guard selectedRole != role else { return }
                            clearFields()
                            selectedRole = role
                            model.message = nil
                        }
                        Button {
                            focus = nil
                            email = "\(selectedRole.rawValue)@example.com"
                            password = "7" + UUID().uuidString.prefix(11)
                            confirmation = mode == .register ? password : ""
                            model.message = nil
                        } label: {
                            Label("Fill sample details", systemImage: "text.badge.plus")
                                .frame(maxWidth: .infinity, minHeight: 32)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .accessibilityIdentifier("demo.fill")
                        Text("Use sample details only. No online account is created.")
                            .font(.footnote).foregroundStyle(NexusTheme.secondary)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Sample email").font(.subheadline.bold())
                            TextField("\(selectedRole.rawValue)@example.com", text: $email)
                                .focused($focus, equals: .email).submitLabel(.next)
                                .onSubmit { focus = .password }
                                .keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .privacySensitive()
                                .accessibilityLabel("Sample email").accessibilityIdentifier("demo.email").demoFieldStyle()
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Sample password").font(.subheadline.bold())
                            SecureField("Enter a sample password", text: $password)
                                .focused($focus, equals: .password)
                                .submitLabel(mode == .register ? .next : .done)
                                .onSubmit {
                                    if mode == .register { focus = .confirmation } else { submit() }
                                }
                                .privacySensitive()
                                .accessibilityLabel("Sample password").accessibilityIdentifier("demo.password").demoFieldStyle()
                            Text("Use 8–128 characters, including a number.")
                                .font(.footnote).foregroundStyle(NexusTheme.secondary)
                        }
                        if mode == .register {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Confirm sample password").font(.subheadline.bold())
                                SecureField("Re-enter the sample password", text: $confirmation)
                                    .focused($focus, equals: .confirmation).submitLabel(.done)
                                    .onSubmit { submit() }
                                    .accessibilityLabel("Confirm sample password").demoFieldStyle()
                            }
                        }
                        if let message = model.message {
                            NexusFeedback(message: message, problem: true)
                        }
                        Button(action: submit) {
                            Text(mode == .login ? "Sign in to demo" : "Register for demo")
                                .font(.headline).foregroundStyle(NexusTheme.onAccent)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(StudioAction())
                        .accessibilityIdentifier("demo.enter")
                    }
                }
            }
            .padding().frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .safeAreaPadding(.top, 4)
        .safeAreaPadding(.bottom, 16)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(NexusTheme.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .scrollDismissesKeyboard(.interactively)
        .background(NexusTheme.background)
        .foregroundStyle(NexusTheme.text)
        .onChange(of: mode) { _, _ in
            clearFields()
            model.message = nil
        }
        .onChange(of: phase) { _, next in
            if next == .background { clearFields() }
        }
    }

    private func clearFields() {
        focus = nil
        email = ""
        password = ""
        confirmation = ""
    }

    private func submit() {
        focus = nil
        guard model.role == nil else { return }
        if model.enter(mode: mode, email: email, password: password,
                       confirmation: confirmation, selectedRole: selectedRole) {
            clearFields()
        }
    }
}

struct DemoRoleChoices: View {
    let selection: DemoRole
    let select: (DemoRole) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.nexusQuietMotion) private var quiet
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func identity(_ role: DemoRole) -> (symbol: String, detail: String) {
        switch role {
        case .player: ("gamecontroller", "Reels, squads and training")
        case .coach: ("calendar", "Bookings and practice plans")
        case .admin: ("shield", "Reports and coach reviews")
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            ForEach(DemoRole.allCases) { role in
                let isSelected = selection == role
                Button {
                    select(role)
                } label: {
                    HStack(spacing: 12) {
                        if !typeSize.isAccessibilitySize {
                            Image(systemName: identity(role).symbol)
                                .frame(width: 26).accessibilityHidden(true)
                                .foregroundStyle(isSelected ? NexusTheme.accent : NexusTheme.secondary)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(role.title).font(.body.weight(.semibold))
                            Text(identity(role).detail).font(.footnote)
                                .foregroundStyle(NexusTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isSelected ? NexusTheme.accent : NexusTheme.secondary)
                            .contentTransition(reduceMotion || quiet ? .identity : .symbolEffect(.replace))
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .background(NexusTheme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(isSelected ? NexusTheme.accent : .clear, lineWidth: 1.5)
                            .accessibilityHidden(true)
                    }
                    .animation(NexusMotion.response(reduced: quiet || reduceMotion), value: isSelected)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(role.title)
                .accessibilityHint(identity(role).detail)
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
