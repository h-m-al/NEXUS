import SwiftUI

@MainActor
struct FirebasePreferencesForm: View {
    let model: FirebaseWorkspaceModel
    let openRoom: (String) -> Void
    @State private var saved: PrivatePreferencesRecord?
    @State private var draft = SquadPreferences()

    var body: some View {
        Section("Profile & privacy") {
            if let saved {
                Toggle("Personalize squad suggestions", isOn: $draft.personalized)
                Picker("Favourite game", selection: $draft.favouriteGame) {
                    Text("No preference").tag(String?.none)
                    ForEach(CommunityGame.allCases, id: \.self) { game in
                        Text(game.rawValue).tag(Optional(game.rawValue))
                    }
                }
                Button("Save preferences") {
                    model.perform {
                        let result = try await FirebasePrivatePreferences(account: model.account).save(draft, basedOn: saved)
                        apply(result)
                        return "Squad preferences saved."
                    }
                }.disabled(saved.squad == draft)
            }
            Button("Reload preferences", action: reload)
        }
        .task { if saved == nil { reload() } }

        if let saved {
            Section {
                ForEach(LobbyMatch.catalog(using: saved.squad.matching)) { match in
                    Button {
                        openRoom(LoungeRoom.squad(match.lobby).id)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(match.lobby.title).font(.headline)
                            Text(([match.lobby.game.rawValue] + match.reasons).joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }.accessibilityHint("Open this lounge and see its members")
                }
            } header: {
                Text(saved.squad.personalized ? "Recommended squad lounges" : "Squad lounges")
            } footer: {
                Text("Choose a lounge from the squad catalog to see its current members.")
            }
        }
    }

    private func reload() {
        model.perform {
            let result = try await FirebasePrivatePreferences(account: model.account).load()
            apply(result)
            return nil
        }
    }

    private func apply(_ result: PrivatePreferencesRecord) {
        saved = result
        draft = result.squad
    }
}
