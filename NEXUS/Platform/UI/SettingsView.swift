import SwiftUI

struct NexusSettingsView: View {
    @Bindable var model: DeviceSettingsModel
    let signOut: () -> Void
    @State private var confirmation: Choice?
    private enum Choice: String, Identifiable {
        case reset, signOut
        var id: Self { self }
    }

    private func binding<T>(_ key: WritableKeyPath<DeviceSettings, T>) -> Binding<T> {
        Binding(get: { model.values[keyPath: key] }, set: { model.set(key, $0) })
    }

    var body: some View {
        Form {
            Section {
                Label(model.persona.rawValue.capitalized + " demo", systemImage: "person.crop.circle")
            } header: { Text("Account") } footer: {
                Text("This role shares one local persona on this device.")
            }
            if model.unavailable {
                Section {
                    Text(model.error ?? "Preferences are unavailable.")
                    Button("Try again", action: model.refresh)
                }
            } else {
                Section("Appearance & accessibility") {
                    Picker("Appearance", selection: binding(\.appearance)) {
                        ForEach(InterfaceAppearance.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    Toggle("Reduce effects", isOn: binding(\.reduceEffects))
                }
                if model.persona != .admin {
                    Section {
                        Toggle("Personalize discovery", isOn: binding(\.personalized))
                        Toggle("Appear in teammate suggestions", isOn: binding(\.discoverable))
                        Toggle("Accept direct messages", isOn: binding(\.acceptsMessages))
                        Toggle("Show unread count", isOn: binding(\.unreadBadge))
                    } header: { Text("Notifications & privacy") } footer: {
                        Text("Likes, bookmarks and gaming preferences can influence discovery. Message and visibility choices apply to the other demo persona on this device.")
                    }
                    Section("Audio & video") {
                        Toggle("Start highlights muted", isOn: binding(\.muteVideo))
                        Toggle("Join lounges muted", isOn: binding(\.joinMuted))
                    }
                }
                if let error = model.error {
                    Text(error).foregroundStyle(NexusTheme.danger)
                } else if let status = model.statusMessage {
                    Label(status, systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(NexusTheme.secondary)
                }
            }
            Section {
                NavigationLink("Usage data") { AnalyticsPrivacyView() }
                NavigationLink("About NEXUS") {
                    List {
                        LabeledContent("Product", value: "NEXUS")
                        LabeledContent("Mode", value: "On-device demonstration")
                        Text("Demo profiles, squads and sessions stay on this device. Sign in with an online account to play with other people.")
                    }.navigationTitle("About NEXUS")
                }
                Button("Restore default preferences", role: .destructive) { confirmation = .reset }
                    .disabled(!model.unavailable && model.values.isDefault)
                Button("Sign out", role: .destructive) { confirmation = .signOut }
            }
        }
        .navigationTitle("Settings")
        .onAppear(perform: model.refresh)
        .confirmationDialog(confirmation == .reset ? "Restore default preferences?" : "Leave this demo session?",
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            titleVisibility: .visible, presenting: confirmation) { choice in
                if choice == .reset { Button("Restore defaults", role: .destructive) { model.reset() } }
                else { Button("Sign out", role: .destructive, action: signOut) }
                Button("Cancel", role: .cancel) {}
        } message: { choice in
            Text(choice == .reset ? "This restores only this role’s preferences, including its message and discovery permissions." : "The next person selecting this role can resume its local activity.")
        }
    }
}
