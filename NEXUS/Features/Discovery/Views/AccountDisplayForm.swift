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
    @State private var notice: String?

    var body: some View {
        Form {
            if saved != nil {
                Section("Display and playback") {
                    Picker("Appearance", selection: $draft.appearance) {
                        ForEach(AccountDisplaySettings.Appearance.allCases, id: \.self) { mode in
                            Text(mode.rawValue.capitalized).tag(mode)
                        }
                    }
                    Toggle("Reduce in-app animations", isOn: $draft.reduceMotion)
                    Toggle("Start clips muted", isOn: $draft.muteClips)
                }
                Button("Save settings") { Task { await update(save: true) } }.disabled(draft == saved?.settings)
                Button("Use defaults") { draft = AccountDisplaySettings() }
            }
            if busy { ProgressView() }
            if let notice { Text(notice) }
            Button("Reload settings") { Task { await update(save: false) } }
        }.navigationTitle("Display and playback").disabled(busy).task { await update(save: false) }
    }

    private func update(save: Bool) async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do {
            let result: FirebaseDisplaySettings.Saved
            if save, let saved { result = try await service.save(draft, basedOn: saved) }
            else { result = try await service.load() }
            saved = result; draft = result.settings; apply(result.settings)
            notice = save ? "Settings saved." : nil
        } catch { notice = error.localizedDescription }
    }
}
