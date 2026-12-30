import Foundation
import SwiftUI

extension EnvironmentValues {
    @Entry var nexusDefaultClipMute = true
}

@MainActor
struct AccountDisplayForm: View {
    let service: FirebaseDisplaySettings
    let apply: (AccountDisplaySettings) -> Void
    @State private var saved: FirebaseDisplaySettings.Saved?
    @State private var draft = AccountDisplaySettings()
    @State private var busy = false
    @State private var savedNotice = false
    @State private var problem: String?
    @State private var discard = false
    @State private var leaving = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var hasChanges: Bool {
        guard let saved else { return false }
        return draft != saved.settings
    }

    var body: some View {
        Form {
            if saved != nil {
                Section {
                    StudioHeading(symbol: "circle.lefthalf.filled", eyebrow: "Appearance",
                        title: draft.appearance.rawValue.capitalized, detail: "Your saved appearance follows this account across workspaces and devices.")
                    Picker("Appearance", selection: $draft.appearance) {
                        ForEach(AccountDisplaySettings.Appearance.allCases, id: \.self) { mode in
                            Text(mode.rawValue.capitalized).tag(mode)
                        }
                    }
                    .accessibilityIdentifier("settings.appearance")
                    Toggle("Reduce in-app animations", isOn: $draft.reduceMotion)
                    Toggle("Start clips muted", isOn: $draft.muteClips)
                } header: {
                    Text("Display and playback")
                } footer: {
                    if reduced {
                        Text("Reduce Motion is on for this device. Animations will stay reduced.")
                    }
                    if hasChanges {
                        Text("Unsaved changes. Your previous settings still apply until you save.")
                    }
                }
            }
            Section {
                if busy {
                    ProgressView(saved == nil ? "Loading preferences" : "Checking preferences")
                } else if let problem {
                    NexusFeedback(message: problem, problem: true)
                } else if savedNotice && !hasChanges {
                    NexusFeedback(message: "Settings saved.")
                }
                if saved != nil {
                    Button("Save settings") { Task { await update(save: true) } }
                        .buttonStyle(StudioAction())
                        .disabled(!hasChanges)
                        .accessibilityIdentifier("display.save")
                    Button("Use defaults") { draft = AccountDisplaySettings() }
                        .disabled(draft == AccountDisplaySettings())
                }
                Button("Reload settings") {
                    if hasChanges { discard = true }
                    else { Task { await update(save: false) } }
                }
            }
        }
        .nexusReadingColumn(maximum: 600)
        .navigationTitle("Display and playback")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(busy)
        .navigationBarBackButtonHidden(hasChanges || busy)
        .toolbar {
            if hasChanges {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Back", systemImage: "chevron.backward") { leaving = true }
                        .disabled(busy).accessibilityIdentifier("display.back")
                }
            }
        }
        .alert("Discard display changes?", isPresented: $leaving) {
            Button("Discard changes", role: .destructive) { if !busy { dismiss() } }
            Button("Keep editing", role: .cancel) {}
        } message: { Text("Your previous appearance and playback settings will stay in use.") }
        .alert("Reload your settings?", isPresented: $discard) {
            Button("Keep editing", role: .cancel) {}
            Button("Reload", role: .destructive) { Task { await update(save: false) } }
        } message: {
            Text("Reloading will replace the changes you haven’t saved.")
        }
        .onChange(of: draft) { _, next in
            if next != saved?.settings { savedNotice = false }
        }
        .task { if saved == nil { await update(save: false) } }
    }

    private func update(save: Bool) async {
        guard !busy else { return }
        busy = true
        savedNotice = false
        problem = nil
        defer { busy = false }
        do {
            let result: FirebaseDisplaySettings.Saved
            if save, let saved { result = try await service.save(draft, basedOn: saved) }
            else { result = try await service.load() }
            guard !Task.isCancelled, service.account.identity?.userID == result.uid else { return }
            let confirmed = !save || draft == result.settings
            saved = result
            draft = result.settings
            apply(result.settings)
            if !confirmed {
                problem = "Another device changed these settings. The latest saved values are shown."
            }
            savedNotice = save && confirmed
        } catch {
            guard !Task.isCancelled else { return }
            problem = (save ? "Save could not be confirmed. " : "") + error.localizedDescription
        }
    }
}
