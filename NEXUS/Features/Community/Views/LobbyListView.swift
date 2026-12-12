import SwiftUI

struct LobbyListView: View {
    @Bindable var model: CommunityViewModel
    @State private var leaving: GameLobby?
    @State private var problem: String?

    var body: some View {
        Group {
            if let message = model.loadError {
                CommunityLoadError(message: message, retry: model.refresh)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        LobbyFilterControls(model: model)
                        Text("Demo squads").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text("Sorted by your gamer profile. Joins are saved on this device.")
                            .font(.subheadline).foregroundStyle(NexusTheme.secondary)
                        if model.visibleLobbies.isEmpty {
                            ContentUnavailableView {
                                Label("No matching squads", systemImage: "person.2.slash")
                            } description: {
                                Text("Try a different game, rank or language.")
                            } actions: {
                                Button("Clear search and filters") { model.filters = LobbyFilters() }
                            }
                        }
                        ForEach(model.visibleLobbies) { match in
                            lobbyCard(match)
                        }
                    }
                    .padding()
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                .background(NexusTheme.background)
            }
        }
        .navigationTitle("Find your squad")
        .searchable(text: $model.filters.search, prompt: "Search squads, games or hosts")
        .onAppear(perform: model.refresh)
        .confirmationDialog("Leave this squad?", isPresented: Binding(
            get: { leaving != nil }, set: { if !$0 { leaving = nil } }
        ), titleVisibility: .visible, presenting: leaving) { lobby in
            Button("Leave \(lobby.title)", role: .destructive) { changeMembership(false, lobby: lobby) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Could not change membership", isPresented: Binding(
            get: { problem != nil }, set: { if !$0 { problem = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

    private func lobbyCard(_ match: LobbyMatch) -> some View {
        let lobby = match.lobby
        let joined = model.snapshot.joinedIDs.contains(lobby.id)
        let occupied = lobby.occupants + (joined ? 1 : 0)
        return NexusCard {
            VStack(alignment: .leading, spacing: 9) {
                NexusBadge(lobby.game.rawValue)
                Text(lobby.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Text("Hosted by @\(lobby.host)").font(.subheadline).foregroundStyle(NexusTheme.secondary)
                Text(lobby.goal)
                Text([lobby.rank.rawValue, lobby.language.rawValue, lobby.style.rawValue].joined(separator: " · "))
                    .font(.subheadline.weight(.medium))
                Label("\(occupied) of \(lobby.capacity) spots filled", systemImage: "person.2")
                if !match.reasons.isEmpty {
                    Text("Matches: \(match.reasons.joined(separator: " · "))")
                        .font(.footnote).foregroundStyle(NexusTheme.secondary)
                }
                if joined {
                    Button("Leave squad") { leaving = lobby }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Leave \(lobby.title)")
                } else if occupied < lobby.capacity {
                    Button("Join squad") { changeMembership(true, lobby: lobby) }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(NexusTheme.onAccent)
                        .accessibilityLabel("Join \(lobby.title)")
                } else {
                    Label("Squad full", systemImage: "person.2.fill").font(.subheadline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func changeMembership(_ joined: Bool, lobby: GameLobby) {
        do { try model.setJoined(joined, lobbyID: lobby.id) }
        catch { problem = error.localizedDescription }
    }
}

private struct LobbyFilterControls: View {
    @Bindable var model: CommunityViewModel
    @State private var expanded = true

    var body: some View {
        NexusCard {
            DisclosureGroup("Filter squads", isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("Game") {
                        Picker("Game", selection: $model.filters.game) {
                            Text("All games").tag(nil as CommunityGame?)
                            ForEach(CommunityGame.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                        }
                    }
                    LabeledContent("Rank") {
                        Picker("Rank", selection: $model.filters.rank) {
                            Text("Any rank").tag(nil as CommunityRank?)
                            ForEach(CommunityRank.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                        }
                    }
                    LabeledContent("Language") {
                        Picker("Language", selection: $model.filters.language) {
                            Text("Any language").tag(nil as CommunityLanguage?)
                            ForEach(CommunityLanguage.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                        }
                    }
                    Toggle("Joined squads only", isOn: $model.filters.joinedOnly)
                    if model.filters != LobbyFilters() {
                        Button("Clear search and filters") { model.filters = LobbyFilters() }
                    }
                }
                .pickerStyle(.menu)
                .padding(.top, 8)
            }
        }
    }
}
