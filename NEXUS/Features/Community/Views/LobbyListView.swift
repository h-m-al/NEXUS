import SwiftUI

struct LobbyListView: View {
    @Bindable var model: CommunityViewModel
    var preferences: NexusPreferences? = nil
    var isDiscoverable: (String) -> Bool = { _ in true }
    var startMuted = true
    var openConversation: ((String) -> Void)? = nil
    @State private var creating = false
    @State private var showTeammates = false
    @State private var leaving: GameLobby?
    @State private var problem: String?

    var body: some View {
        let activePreferences = preferences ?? model.preferences
        let matches = model.rankedLobbies(using: activePreferences)
        Group {
            if let message = model.loadError {
                CommunityLoadError(message: message, retry: model.refresh)
            } else if !model.hasLoaded {
                ProgressView("Loading community")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Button("Create squad", systemImage: "plus") { creating = true }
                                .buttonStyle(.borderedProminent)
                                .foregroundStyle(NexusTheme.onAccent)
                            Button("Teammates", systemImage: "person.2") { showTeammates = true }
                                .buttonStyle(.bordered)
                        }
                        LobbyFilterControls(filters: $model.filters)
                        Text("Squad directory").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text("Squad seats are shared by demo personas on this device.")
                            .font(.subheadline).foregroundStyle(NexusTheme.secondary)
                        if model.filters != LobbyFilters() && !matches.isEmpty {
                            NexusCard {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Matching squads: \(matches.count)")
                                        .font(.subheadline.bold())
                                    Button("Clear active filters") {
                                        model.filters = LobbyFilters()
                                    }
                                    .buttonStyle(.bordered)
                                    .accessibilityLabel("Clear active filters")
                                }
                            }
                        }
                        if matches.isEmpty {
                            ContentUnavailableView {
                                Label("No matching squads", systemImage: "person.2.slash")
                            } description: {
                                Text("Try a different game, rank or language.")
                            } actions: {
                                Button("Clear search and filters") { model.filters = LobbyFilters() }
                            }
                        }
                        ForEach(matches) { match in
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
        .refreshable { model.refresh() }
        .sheet(isPresented: $creating) { SquadComposer(model: model) }
        .sheet(isPresented: $showTeammates) {
            NavigationStack {
                TeammateListView(model: model, preferences: activePreferences, discoverable: isDiscoverable,
                                 openConversation: openConversation.map { open in
                                    { id in showTeammates = false; open(id) }
                                 })
            }
        }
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
        let occupied = model.occupiedSeats(in: lobby)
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
                    Text("\(match.score) match points · \(match.reasons.joined(separator: " · "))")
                        .font(.footnote).foregroundStyle(NexusTheme.secondary)
                }
                if joined {
                    NavigationLink {
                        LoungeDetailView(model: model, room: LoungeRoom.squad(lobby), startMuted: startMuted)
                    } label: {
                        Label("Open squad lounge", systemImage: "headphones")
                    }
                    Button("Leave squad") { leaving = lobby }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Leave \(lobby.title)")
                } else if occupied < lobby.capacity {
                    Button("Join squad") { changeMembership(true, lobby: lobby) }
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(NexusTheme.onAccent)
                        .accessibilityLabel("Join \(lobby.title)")
                } else {
                    let position = model.waitlistPosition(for: lobby.id)
                    let waitingCount = model.waitlist(for: lobby.id).count
                    Label("Squad full", systemImage: "person.2.fill").font(.subheadline)
                    if let position {
                        Label("Waitlist position #\(position) of \(waitingCount)", systemImage: "clock.badge.checkmark")
                            .font(.subheadline)
                            .foregroundStyle(NexusTheme.secondary)
                        Button("Leave waitlist") { updateWaitlist(join: false, lobby: lobby) }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Leave waitlist for \(lobby.title)")
                    } else {
                        if waitingCount > 0 {
                            Text("\(waitingCount) waiting on this device")
                                .font(.footnote)
                                .foregroundStyle(NexusTheme.secondary)
                        }
                        Button("Join waitlist") { updateWaitlist(join: true, lobby: lobby) }
                            .buttonStyle(.borderedProminent)
                            .foregroundStyle(NexusTheme.onAccent)
                            .accessibilityLabel("Join waitlist for \(lobby.title)")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func changeMembership(_ joined: Bool, lobby: GameLobby) {
        do { try model.setJoined(joined, lobbyID: lobby.id) }
        catch { problem = error.localizedDescription }
    }

    private func updateWaitlist(join: Bool, lobby: GameLobby) {
        do {
            if join {
                try model.joinWaitlist(lobbyID: lobby.id)
            } else {
                try model.leaveWaitlist(lobbyID: lobby.id)
            }
        } catch {
            problem = error.localizedDescription
        }
    }
}

struct LobbyFilterControls: View {
    @Binding var filters: LobbyFilters
    @State private var expanded = true

    var body: some View {
        NexusCard {
            DisclosureGroup("Filter squads", isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("Game") {
                        Picker("Game", selection: $filters.game) {
                            Text("All games").tag(nil as CommunityGame?)
                            ForEach(CommunityGame.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                        }
                    }
                    LabeledContent("Rank") {
                        Picker("Rank", selection: $filters.rank) {
                            Text("Any rank").tag(nil as CommunityRank?)
                            ForEach(CommunityRank.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                        }
                    }
                    LabeledContent("Language") {
                        Picker("Language", selection: $filters.language) {
                            Text("Any language").tag(nil as CommunityLanguage?)
                            ForEach(CommunityLanguage.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                        }
                    }
                    LabeledContent("Play style") {
                        Picker("Play style", selection: $filters.style) {
                            Text("Either style").tag(nil as PlayStyle?)
                            ForEach(PlayStyle.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                        }
                    }
                    Toggle("Joined squads only", isOn: $filters.joinedOnly)
                    if filters != LobbyFilters() {
                        Button("Clear search and filters") { filters = LobbyFilters() }
                    }
                }
                .pickerStyle(.menu)
                .padding(.top, 8)
            }
        }
    }
}
