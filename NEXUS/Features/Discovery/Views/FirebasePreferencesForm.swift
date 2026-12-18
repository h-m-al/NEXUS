import SwiftUI

@MainActor
struct FirebasePreferencesForm: View {
    let model: FirebaseWorkspaceModel
    var showSettings = true
    let openRoom: (String) -> Void
    @State private var selectedSquad: GameLobby?
    @State private var saved: PrivatePreferencesRecord?
    @State private var draft = SquadPreferences()
    @State private var profile: GamerCard?

    var body: some View {
        Section(showSettings ? "Profile & privacy" : "Squad finder") {
            if showSettings, let saved {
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
                        try await apply(result)
                        return "Squad preferences saved."
                    }
                }.disabled(saved.squad == draft)
            }
            Button("Reload preferences", action: reload)
        }
        .task { if saved == nil { reload() } }

        if let selectedSquad {
            FirebaseSquadDetail(model: model, squad: selectedSquad, back: { self.selectedSquad = nil }, openRoom: openRoom)
                .id(selectedSquad.id)
        } else if let saved {
            Section {
                ForEach(LobbyMatch.catalog(using: saved.squad.matching(profile: profile))) { match in
                    Button {
                        selectedSquad = match.lobby
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(match.lobby.title).font(.headline)
                            Text(([match.lobby.game.rawValue] + match.reasons).joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }.accessibilityHint("View the squad and its available seats")
                }
            } header: {
                Text(saved.squad.personalized ? "Recommended squads" : "Squads")
            } footer: {
                Text("Choose a squad to see its available seats. Members can open its lounge.")
            }
        }
    }

    private func reload() {
        model.perform {
            let result = try await FirebasePrivatePreferences(account: model.account).load()
            try await apply(result)
            return nil
        }
    }

    private func apply(_ result: PrivatePreferencesRecord) async throws {
        saved = result
        draft = result.squad
        profile = nil
        profile = try await FirebasePrivatePreferences(account: model.account).squadProfile(for: result)
    }
}
