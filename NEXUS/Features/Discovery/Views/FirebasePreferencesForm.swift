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
    @State private var filters = LobbyFilters()
    @State private var customSquads: [GameLobby] = []
    @State private var joinedIDs = Set<String>()
    @State private var composing = false
    @State private var finding = false
    @State private var matchNotice: String?
    @State private var newSquadID = ""
    private var directory: FirebaseSquadDirectory { FirebaseSquadDirectory(account: model.account) }

    var body: some View {
        Section(showSettings ? "Match preferences" : "Squad finder") {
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
            if !showSettings && selectedSquad == nil {
                TextField("Search squads, games or hosts", text: $filters.search)
                LobbyFilterControls(filters: $filters)
                Button("Create squad", systemImage: "plus") {
                    newSquadID = "squad-" + UUID().uuidString
                    composing = true
                }
            }
            Button(showSettings ? "Reload preferences" : "Refresh squads", action: reload)
        }
        .task { if saved == nil { reload() } }
        .sheet(isPresented: $composing) {
            SquadComposer(draft: SquadDraft(
                game: saved?.squad.favouriteGame.flatMap(CommunityGame.init(rawValue:)) ?? .rocketLeague,
                rank: profile.flatMap { CommunityRank(rawValue: $0.rank) } ?? .gold,
                language: profile.flatMap { CommunityLanguage(rawValue: $0.language) } ?? .english,
                style: profile.flatMap { PlayStyle(rawValue: $0.style) } ?? .casual)) { draft in
                guard let uid = model.account.identity?.userID else { throw IdentityIssue.signInAgain }
                let lobby = try draft.lobby(host: uid, id: newSquadID)
                let listing = ConnectedSquadListing(id: lobby.id, ownerUID: uid, title: lobby.title, goal: lobby.goal,
                    game: lobby.game.rawValue, rank: lobby.rank.rawValue, language: lobby.language.rawValue,
                    style: lobby.style.rawValue, capacity: lobby.capacity)
                try await directory.create(listing)
                try await loadDirectory()
                filters = LobbyFilters()
                selectedSquad = lobby
            }
        }

        if let selectedSquad {
            FirebaseSquadDetail(model: model, squad: selectedSquad, back: { self.selectedSquad = nil; reload() }, openRoom: openRoom)
                .id(selectedSquad.id)
        } else if !showSettings, let saved {
            Section {
                let results = LobbyMatch.catalog(using: saved.squad.matching(profile: profile), additional: customSquads,
                                                 filters: filters, joinedIDs: joinedIDs)
                if !showSettings, !results.isEmpty {
                    if finding {
                        ProgressView("Finding squad")
                        Button("Cancel search") { finding = false }
                    } else {
                        Button("Find squad", systemImage: "magnifyingglass") { matchNotice = nil; finding = true }
                    }
                    if let matchNotice { Text(matchNotice).foregroundStyle(.secondary) }
                }
                if results.isEmpty {
                    ContentUnavailableView {
                        Label("No matching squads", systemImage: "person.2.slash")
                    } description: {
                        Text("Try a different game, rank or language.")
                    } actions: {
                        Button("Clear search and filters") { filters = LobbyFilters() }
                    }
                }
                ForEach(results) { match in
                    Button {
                        finding = false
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
            .onChange(of: filters) { _, _ in finding = false; matchNotice = nil }
            .task(id: finding) {
                guard finding else { return }
                let matches = LobbyMatch.catalog(using: saved.squad.matching(profile: profile), additional: customSquads,
                                                 filters: filters, joinedIDs: joinedIDs)
                do {
                    let id = try await FirebaseSquadMembership(account: model.account).firstAvailable(
                        in: matches.map { ($0.id, $0.lobby.capacity) })
                    try Task.checkCancellation()
                    finding = false
                    if let match = matches.first(where: { $0.id == id }) { selectedSquad = match.lobby }
                    else { matchNotice = "Matching squads are full. Open one to join its waitlist." }
                } catch {
                    guard !Task.isCancelled else { return }
                    finding = false
                    matchNotice = error.localizedDescription
                }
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

    private func loadDirectory() async throws {
        let listings = try await directory.listings()
        let own = try await directory.joinedIDs()
        let squads = try listings.map { listing in
            guard let game = CommunityGame(rawValue: listing.game), let rank = CommunityRank(rawValue: listing.rank),
                  let language = CommunityLanguage(rawValue: listing.language), let style = PlayStyle(rawValue: listing.style)
            else { throw CaseServiceIssue.invalidResponse }
            return GameLobby(id: listing.id, title: listing.title, host: listing.ownerUID, goal: listing.goal,
                             game: game, rank: rank, language: language, style: style, occupants: 0, capacity: listing.capacity)
        }
        customSquads = squads
        joinedIDs = own
    }

    private func apply(_ result: PrivatePreferencesRecord) async throws {
        saved = result
        draft = result.squad
        guard !showSettings else { return }
        profile = nil
        profile = try await FirebasePrivatePreferences(account: model.account).squadProfile(for: result)
        try await loadDirectory()
    }
}
