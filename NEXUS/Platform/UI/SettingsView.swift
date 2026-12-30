import Foundation
import SwiftUI

struct NexusSettingsView: View {
    @Bindable var model: DeviceSettingsModel
    @AppStorage(StudioAppearance.key) private var mode = InterfaceAppearance.dark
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
                StudioHeading(symbol: "person.crop.circle", eyebrow: "On this device",
                              title: model.persona.rawValue.capitalized + " demo",
                              detail: "Manage how NEXUS looks and what you share.")
            } header: { Text("Account") } footer: {
                Text("People who select this role share its demo data.")
            }
            if model.unavailable {
                Section {
                    Text(model.error ?? "Preferences are unavailable.")
                    Button("Try again", action: model.refresh)
                }
            } else {
                Section("Appearance & accessibility") {
                    Picker("Appearance", selection: $mode) {
                        ForEach(InterfaceAppearance.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    .accessibilityIdentifier("settings.appearance")
                    Text("Appearance follows you across roles and sign-in on this device.").font(.footnote).foregroundStyle(NexusTheme.secondary)
                    Toggle("Reduce effects", isOn: binding(\.reduceEffects))
                }
                if model.persona != .admin {
                    Section {
                        Toggle("Personalize discovery", isOn: binding(\.personalized))
                        Toggle("Appear in teammate suggestions", isOn: binding(\.discoverable))
                        Toggle("Accept direct messages", isOn: binding(\.acceptsMessages))
                        Toggle("Show unread count in Inbox", isOn: binding(\.unreadBadge))
                        .accessibilityIdentifier("settings.unread")
                    } header: { Text("Notifications & privacy") } footer: {
                        Text("Likes, bookmarks and gaming preferences can influence discovery. Message and visibility choices apply to the other demo persona on this device.")
                    }
                    Section("Audio & video") {
                        Toggle("Start highlights muted", isOn: binding(\.muteVideo))
                        Label("Every lounge opens with the microphone off.", systemImage: "mic.slash.fill")
                            .font(.subheadline).foregroundStyle(NexusTheme.secondary)
                    }
                }
                if let error = model.error { Text(error).foregroundStyle(NexusTheme.danger) }
            }
            Section {
                NavigationLink { StudioPrivacyGuide(connected: false) } label: {
                    Label("Privacy and safety", systemImage: "hand.raised")
                }
                .accessibilityIdentifier("settings.safety")
                NavigationLink { AnalyticsPrivacyView() } label: {
                    Label("Usage data", systemImage: "chart.bar")
                }
                .accessibilityIdentifier("settings.analytics")
                NavigationLink {
                    List {
                        StudioMark(size: 58)
                        LabeledContent("Product", value: "NEXUS")
                        if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                            LabeledContent("Version", value: version)
                        }
                        LabeledContent("Mode", value: "On-device demonstration")
                        Text("This demo uses local profiles, squads and sessions. It cannot send messages or voice to another device.")
                    }.navigationTitle("About NEXUS")
                } label: { Label("About NEXUS", systemImage: "info.circle") }
                .accessibilityIdentifier("settings.about")
                Button("Restore default preferences", role: .destructive) { confirmation = .reset }
                Button("Sign out", role: .destructive) { confirmation = .signOut }
            }
        }
        .nexusReadingColumn()
        .navigationTitle("Settings")
        .onAppear(perform: model.refresh)
        .confirmationDialog(confirmation == .reset ? "Restore default preferences?" : "Leave this demo session?",
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            titleVisibility: .visible, presenting: confirmation) { choice in
                if choice == .reset { Button("Restore defaults", role: .destructive) { model.reset() } }
                else { Button("Sign out", role: .destructive, action: signOut) }
                Button("Cancel", role: .cancel) {}
        } message: { choice in
            Text(choice == .reset ? "This resets preferences for this role only. Your chosen device appearance stays the same." : "The next person selecting this role can resume its local activity.")
        }
    }
}
