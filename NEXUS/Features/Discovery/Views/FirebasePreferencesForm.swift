import Foundation
import SwiftUI

@MainActor
struct FirebasePreferencesForm: View {
    let model: FirebaseWorkspaceModel
    @Binding var requestedGame: CommunityGame?
    @Binding var filters: LobbyFilters
    @Binding var editor: SquadPreferenceEditor
    var showSettings = true
    let openRoom: (String) -> Void
    @State private var selectedSquad: GameLobby?
    @State private var saved: PrivatePreferencesRecord?
    @State private var profile: GamerCard?
    @State private var seats: [String: FirebaseSquadMembership.Roster] = [:]
    @State private var seatProblem = false
    @State private var seatRevision = UUID()
    @State private var count = 20
    @State private var customSquads: [GameLobby] = []
    @State private var joinedIDs = Set<String>()
    @State private var composing = false
    @State private var finding = false
    @State private var confirmReload = false
    @FocusState private var searching: Bool
    @State private var matchNotice: String?
    @State private var newSquadID = ""
    @Environment(\.scenePhase) private var phase
    @State private var directoryStale = false
    @State private var visibleSeats = Set<String>()
    private var directory: FirebaseSquadDirectory { FirebaseSquadDirectory(account: model.account) }
    private var watchingDirectory: Bool {
        !showSettings && phase == .active && selectedSquad == nil && saved != nil &&
            !finding && !composing
    }

    var body: some View {
        Section(showSettings ? "Match preferences" : "Find a squad") {
            if showSettings, let baseline = editor.saved {
                Toggle("Personalize squad suggestions", isOn: $editor.draft.personalized)
                    .accessibilityIdentifier("preferences.personalized")
                Picker("Favourite game", selection: $editor.draft.favouriteGame) {
                    Text("No preference").tag(String?.none)
                    ForEach(CommunityGame.allCases, id: \.self) { game in
                        Text(game.rawValue).tag(Optional(game.rawValue))
                    }
                }
                .accessibilityIdentifier("preferences.game")
                if editor.changed {
                    Label("Unsaved changes · Squad finder still uses your saved settings.", systemImage: "pencil")
                        .font(.footnote).foregroundStyle(NexusTheme.secondary)
                        .accessibilityIdentifier("preferences.unsaved")
                }
                Button("Save preferences") {
                    let edits = editor.draft
                    model.perform {
                        let result = try await FirebasePrivatePreferences(account: model.account).save(edits, basedOn: baseline)
                        try await apply(result, replacing: true)
                        return "Squad preferences saved."
                    }
                }
                .buttonStyle(StudioAction())
                .disabled(!editor.changed)
                .accessibilityIdentifier("preferences.save")
            }
            if !showSettings && selectedSquad == nil {
                TextField("Game, host, rank, region or language", text: $filters.search)
                    .autocorrectionDisabled().accessibilityIdentifier("squad.search")
                    .focused($searching).submitLabel(.search)
                    .onSubmit { searching = false }
                    .accessibilityHint("Combine a game, location and language.")
                LobbyFilterControls(filters: $filters)
                Button("Create squad", systemImage: "plus") {
                    finding = false
                    searching = false
                    newSquadID = "squad-" + UUID().uuidString
                    composing = true
                }
            }
            Button(showSettings ? "Reload preferences" : "Refresh squads") {
                if showSettings, editor.changed { confirmReload = true }
                else { reload() }
            }
            .alert("Discard your edits?", isPresented: $confirmReload) {
                Button("Reload saved preferences", role: .destructive) { reload(replacing: true) }
                Button("Keep editing", role: .cancel) { }
            } message: {
                Text("Reloading will replace your changes with the last saved match preferences.")
            }
            if directoryStale && !showSettings && selectedSquad == nil {
                Label("Showing the last squad update. Refresh to check for changes.", systemImage: "wifi.exclamationmark")
                    .font(.footnote).foregroundStyle(NexusTheme.gold)
            }
        }
        .onChange(of: requestedGame, initial: true) { _, game in
            guard !showSettings, let game else { return }
            // A reel opens a fresh search, independent of previous squad filters.
            filters = LobbyFilters(game: game)
            selectedSquad = nil
            requestedGame = nil
        }
        .task {
            if showSettings ? !editor.changed : saved == nil { reload() }
        }
        .studioSheet(isPresented: $composing) {
            SquadComposer(draft: SquadDraft(
                game: filters.game ?? saved?.squad.favouriteGame.flatMap(CommunityGame.init(rawValue:)) ?? .rocketLeague,
                rank: profile.flatMap { CommunityRank(rawValue: $0.rank) } ?? .gold,
                language: profile.flatMap { CommunityLanguage(rawValue: $0.language) } ?? .english,
                style: profile.flatMap { PlayStyle(rawValue: $0.style) } ?? .casual, region: filters.region)) { draft in
                guard let uid = model.account.identity?.userID else { throw IdentityIssue.signInAgain }
                let lobby = try draft.lobby(host: uid, id: newSquadID)
                let listing = ConnectedSquadListing(id: lobby.id, ownerUID: uid, title: lobby.title, goal: lobby.goal,
                    game: lobby.game.rawValue, rank: lobby.rank.rawValue, language: lobby.language.rawValue,
                    style: lobby.style.rawValue, capacity: lobby.capacity, region: lobby.region?.rawValue)
                try await directory.create(listing)
                try await loadDirectory()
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
                        Button("Find an available seat", systemImage: "magnifyingglass") { matchNotice = nil; finding = true }
                    }
                    if let matchNotice { Text(matchNotice).foregroundStyle(NexusTheme.secondary) }
                }
                if results.isEmpty {
                    ContentUnavailableView {
                        Label("No matching squads", systemImage: "person.2.slash")
                    } description: {
                        Text("Try a different game, language or play region.")
                    } actions: {
                        Button("Show all squads") { filters = LobbyFilters() }
                    }
                }
                if seatProblem {
                    Label("Seat counts unavailable. Open a squad to check access.", systemImage: "wifi.exclamationmark")
                        .font(.subheadline).foregroundStyle(NexusTheme.gold)
                    Button("Retry seat counts") { seatRevision = UUID() }
                }
                let page = Array(results.prefix(count))
                ForEach(page) { match in
                    Button {
                        finding = false
                        searching = false
                        selectedSquad = match.lobby
                    } label: {
                        squadRow(match)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Check this squad’s seats and lounge access")
                    .accessibilityIdentifier("squad.detail." + match.id)
                    .onScrollVisibilityChange(threshold: 0.1) { visible in
                        if visible { visibleSeats.insert(match.id) } else { visibleSeats.remove(match.id) }
                    }
                    .onDisappear { visibleSeats.remove(match.id) }
                }
                if results.count > count {
                    Button("Show more squads") { count += 20 }
                }
                // Keep this mounted even when the final card scrolls off screen.
                // The parent section owns the task below.
            } header: {
                Text(saved.squad.personalized ? "Recommended squads" : "Squads")
            } footer: {
                Text("Choose a squad to see its available seats. Members can open its lounge.")
            }
            .onChange(of: filters) { _, _ in finding = false; matchNotice = nil; count = 20 }
            .task(id: watchingDirectory) {
                guard watchingDirectory else { return }
                await watchDirectory(viewer: saved.uid)
            }
            .task(id: SeatRead(filters: filters, count: count, revision: seatRevision)) {
                let results = LobbyMatch.catalog(using: saved.squad.matching(profile: profile), additional: customSquads,
                                                 filters: filters, joinedIDs: joinedIDs)
                let ids = Array(results.prefix(count).map(\.id))
                seatProblem = false
                seats = [:]
                guard !ids.isEmpty else { return }
                do {
                    try await Task.sleep(for: .milliseconds(220))
                    let service = FirebaseSquadMembership(account: model.account)
                    for offset in stride(from: 0, to: ids.count, by: 20) {
                        let values = try await service.summaries(Array(ids.dropFirst(offset).prefix(20)))
                        try Task.checkCancellation()
                        seats.merge(values) { _, updated in updated }
                    }
                } catch is CancellationError { }
                catch { if !Task.isCancelled { seatProblem = true } }
            }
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

    private struct SeatRead: Equatable {
        let filters: LobbyFilters
        let count: Int
        let revision: UUID
    }

    private func squadRow(_ match: LobbyMatch) -> some View {
        let lobby = match.lobby
        let latest = seats[lobby.id]
        let joined = latest?.joined ?? joinedIDs.contains(lobby.id)
        return VStack(alignment: .leading, spacing: 8) {
            StudioPair {
                Text(lobby.game.rawValue).font(.subheadline.bold()).foregroundStyle(NexusTheme.accent)
            } second: {
                if let latest {
                    StudioOccupancy(count: latest.count, capacity: lobby.capacity)
                } else {
                    Text(seatProblem ? "Check seats" : "Checking seats…").font(.caption)
                }
            }
            Text(lobby.title).font(.title3.bold()).foregroundStyle(NexusTheme.text)
            Text([lobby.rank.rawValue, lobby.language.rawValue, lobby.style.rawValue, lobby.region?.rawValue]
                .compactMap { $0 }.joined(separator: " · ")).font(.subheadline).foregroundStyle(NexusTheme.secondary)
            if !match.reasons.isEmpty {
                Text(match.reasons.joined(separator: " · ")).font(.footnote).foregroundStyle(NexusTheme.secondary)
            }
            Group {
                if joined {
                    Label("Joined · View squad", systemImage: "person.fill.checkmark")
                } else if let position = latest?.position {
                    Label("Waitlist · #\(position)", systemImage: "clock")
                } else if let latest, latest.count >= lobby.capacity {
                    Label("Full · View waitlist", systemImage: "clock")
                } else {
                    Label("View squad", systemImage: "arrow.right")
                }
            }.font(.subheadline.weight(.semibold)).foregroundStyle(NexusTheme.accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8).contentShape(.rect).accessibilityElement(children: .combine)
    }

    private func reload(replacing: Bool = false) {
        finding = false
        searching = false
        matchNotice = nil
        model.perform {
            let result = try await FirebasePrivatePreferences(account: model.account).load()
            try await apply(result, replacing: replacing)
            return nil
        }
    }

    // Keep the browse screen current even when the filtered catalogue is empty.
    // A manual reload, account switch or activity in a sheet always takes priority.
    private func watchDirectory(viewer: String) async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(directoryStale ? 30 : 12)) } catch { return }
            guard watchingDirectory, model.account.identity?.userID == viewer else { return }
            guard !model.busy else { continue }
            let revision = seatRevision
            let selection = filters
            do {
                let (squads, own) = try await readDirectory()
                try Task.checkCancellation()
                guard watchingDirectory, !model.busy, seatRevision == revision,
                      model.account.identity?.userID == viewer else { continue }
                if customSquads != squads || own != joinedIDs {
                    customSquads = squads
                    joinedIDs = own
                    seatRevision = UUID()
                } else if !visibleSeats.isEmpty && filters == selection {
                    let ids = Array(visibleSeats.sorted().prefix(20))
                    let latest = try await FirebaseSquadMembership(account: model.account).summaries(ids)
                    try Task.checkCancellation()
                    guard watchingDirectory, !model.busy, seatRevision == revision, filters == selection,
                          model.account.identity?.userID == viewer else { continue }
                    seats.merge(latest) { _, new in new }
                }
                directoryStale = false
            } catch is CancellationError { return }
            catch {
                if !Task.isCancelled && revision == seatRevision && watchingDirectory { directoryStale = true }
            }
        }
    }

    private func readDirectory() async throws -> ([GameLobby], Set<String>) {
        guard let viewer = model.account.identity?.userID else { throw IdentityIssue.signInAgain }
        let listings = try await directory.listings()
        let own = try await directory.joinedIDs()
        try Task.checkCancellation()
        guard model.account.identity?.userID == viewer else { throw CancellationError() }
        let squads = try listings.map { listing in
            guard let game = CommunityGame(rawValue: listing.game), let rank = CommunityRank(rawValue: listing.rank),
                  let language = CommunityLanguage(rawValue: listing.language), let style = PlayStyle(rawValue: listing.style)
            else { throw CaseServiceIssue.invalidResponse }
            return GameLobby(id: listing.id, title: listing.title, host: listing.ownerUID, goal: listing.goal,
                             game: game, rank: rank, language: language, style: style, occupants: 0, capacity: listing.capacity,
                             region: listing.region.flatMap(SquadRegion.init(rawValue:)))
        }
        return (squads, own)
    }

    private func loadDirectory() async throws {
        let (squads, own) = try await readDirectory()
        directoryStale = false
        seatRevision = UUID()
        customSquads = squads
        joinedIDs = own
    }

    private func apply(_ result: PrivatePreferencesRecord, replacing: Bool) async throws {
        guard let viewer = model.account.identity?.userID, viewer == result.uid else { throw IdentityIssue.signInAgain }
        if showSettings {
            editor.receive(result, owner: viewer, replacing: replacing)
        } else {
            // Only replace the previous directory after every read succeeds.
            let next = try await FirebasePrivatePreferences(account: model.account).squadProfile(for: result)
            try await loadDirectory()
            guard model.account.identity?.userID == viewer else { throw IdentityIssue.signInAgain }
            profile = next
            saved = result
        }
    }
}
