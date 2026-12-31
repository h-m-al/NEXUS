import Foundation
import SwiftUI

struct LobbyListView: View {
    @Bindable var model: CommunityViewModel
    var preferences: NexusPreferences? = nil
    var isDiscoverable: (String) -> Bool = { _ in true }
    var openConversation: ((String) -> Void)? = nil
    @FocusState private var searching: Bool
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.nexusQuietMotion) private var quiet
    private var reduceMotion: Bool { systemReduceMotion || quiet }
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
                        NavigationLink {
                            LoungeListView(model: model, preferences: activePreferences)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "waveform").font(.title3.weight(.semibold))
                                    .foregroundStyle(NexusTheme.accent)
                                    .frame(width: 42, height: 42)
                                    .background(NexusTheme.raised, in: Circle())
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Voice lounges").font(.headline).foregroundStyle(NexusTheme.text)
                                    Text("Browse rooms and join muted")
                                        .font(.subheadline).foregroundStyle(NexusTheme.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.forward").foregroundStyle(NexusTheme.accent)
                            }
                            .padding(12).nexusSurface().contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Voice lounges")
                        .accessibilityHint("Browse local rooms. Your mic starts off.")
                        .accessibilityIdentifier("lounge.directory")
                        ViewThatFits(in: .horizontal) {
                            HStack { directoryActions }.fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading) { directoryActions }
                        }
                        LobbyFilterControls(filters: $model.filters)
                        StudioPair {
                            Text("\(matches.count) \(matches.count == 1 ? "squad" : "squads")")
                                .font(.headline).accessibilityAddTraits(.isHeader)
                        } second: {
                            if model.filters != LobbyFilters() && !matches.isEmpty {
                                Button("Clear active filters") { model.filters = LobbyFilters() }
                                    .buttonStyle(.bordered)
                            } else {
                                NexusBadge("Local demo")
                            }
                        }
                        Text("Seats are shared by demo players on this device.")
                            .font(.subheadline).foregroundStyle(NexusTheme.secondary)
                        if matches.isEmpty {
                            ContentUnavailableView {
                                Label("No matching squads", systemImage: "person.2.slash")
                            } description: {
                                Text("Try a different game, rank or language.")
                            } actions: {
                                Button("Show all squads") { model.filters = LobbyFilters() }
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
        .navigationTitle("Find a squad")
        .searchable(text: $model.filters.search, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Game, host, rank, region or language")
        .searchFocused($searching)
        .onSubmit(of: .search) { searching = false }
        .scrollDismissesKeyboard(.immediately)
        .onAppear(perform: model.refresh)
        .refreshable { model.refresh() }
        .studioSheet(isPresented: $creating) { SquadComposer(model: model) }
        .studioSheet(isPresented: $showTeammates) {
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
        } message: { _ in
            Text("Leaving ends lounge access and frees your spot for the next player on the waitlist.")
        }
        .alert("Could not change membership", isPresented: Binding(
            get: { problem != nil }, set: { if !$0 { problem = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(problem ?? "")
        }
    }

    @ViewBuilder private var directoryActions: some View {
        Button("Create squad", systemImage: "plus") { searching = false; creating = true }
            .accessibilityIdentifier("squad.create")
            .buttonStyle(.bordered)
        Button("Teammates", systemImage: "person.2") { searching = false; showTeammates = true }
            .accessibilityIdentifier("squad.peers")
            .buttonStyle(.bordered)
    }

    private func lobbyCard(_ match: LobbyMatch) -> some View {
        let lobby = match.lobby
        let joined = model.snapshot.joinedIDs.contains(lobby.id)
        let occupied = model.occupiedSeats(in: lobby)
        return NexusCard {
            VStack(alignment: .leading, spacing: 9) {
                StudioPair {
                    Text(lobby.game.rawValue).font(.subheadline.bold()).foregroundStyle(NexusTheme.accent)
                } second: {
                    StudioOccupancy(count: occupied, capacity: lobby.capacity)
                }
                Text(lobby.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("squad.title." + lobby.id)
                Text("Hosted by @\(lobby.host)").font(.subheadline).foregroundStyle(NexusTheme.secondary)
                Text(lobby.goal)
                if let region = lobby.region { Label(region.rawValue, systemImage: "globe").font(.subheadline) }
                Text([lobby.rank.rawValue, lobby.language.rawValue, lobby.style.rawValue].joined(separator: " · "))
                    .font(.subheadline.weight(.medium))
                if !match.reasons.isEmpty {
                    Text(match.reasons.joined(separator: " · "))
                        .font(.footnote).foregroundStyle(NexusTheme.secondary)
                }
                // Keep the animation host mounted as the seat appears. The other
                // cards, controls and their hit targets never inherit this animation.
                ZStack(alignment: .leading) {
                    if joined {
                        // Only the text owns the status identifier. The symbol
                        // never competes with it or the adjacent navigation link.
                        HStack(spacing: 8) {
                            Image(systemName: "person.fill.checkmark").accessibilityHidden(true)
                            Text("You have a seat")
                                .accessibilityIdentifier("squad.seat." + lobby.id)
                        }
                        .font(.headline).foregroundStyle(NexusTheme.accent)
                        .transition(reduceMotion ? .identity : .opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: joined)
                if joined {
                    NavigationLink {
                        LoungeDetailView(model: model, room: LoungeRoom.squad(lobby))
                    } label: {
                        Label("Open squad lounge", systemImage: "headphones")
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(StudioAction())
                    .accessibilityIdentifier("squad.open." + lobby.id)
                    Button("Leave squad") { leaving = lobby }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Leave \(lobby.title)")
                } else if occupied < lobby.capacity {
                    Button {
                        searching = false
                        guard !model.snapshot.joinedIDs.contains(lobby.id) else { return }
                        changeMembership(true, lobby: lobby)
                    } label: {
                        Label("Join squad", systemImage: "person.badge.plus")
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }
                        .buttonStyle(StudioAction())
                        .accessibilityLabel("Join \(lobby.title)")
                        .accessibilityIdentifier("squad.join." + lobby.id)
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
                            .buttonStyle(StudioAction())
                            .foregroundStyle(NexusTheme.onAccent)
                            .accessibilityLabel("Join waitlist for \(lobby.title)")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .sensoryFeedback(.success, trigger: joined) { _, now in now }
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
    @State private var expanded = false

    private var summary: String {
        let values = [filters.language?.rawValue, filters.rank?.rawValue,
                      filters.style?.rawValue, filters.region?.rawValue, filters.joinedOnly ? "Joined" : nil].compactMap { $0 }
        return values.isEmpty ? "Filter squads" : "Filters · " + values.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let game = filters.game, !expanded {
                Button {
                    filters.game = nil
                } label: {
                    Label(game.rawValue, systemImage: "xmark.circle.fill")
                        .font(.subheadline.weight(.semibold)).padding(.horizontal, 13).padding(.vertical, 9)
                        .background(NexusTheme.raised, in: Capsule()).frame(minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove " + game.rawValue + " filter")
                .accessibilityIdentifier("squad.filter.remove." + game.rawValue)
            }
            DisclosureGroup(summary, isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("Game") {
                        Picker("Game", selection: $filters.game) {
                            Text("All games").tag(nil as CommunityGame?)
                            ForEach(CommunityGame.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                        }
                    }
                    LabeledContent("Play region") {
                        Picker("Play region", selection: $filters.region) {
                            Text("Any region").tag(SquadRegion?.none)
                            ForEach(SquadRegion.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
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
            .frame(minHeight: 44)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(NexusTheme.surface, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct StudioOccupancy: View {
    let count: Int
    let capacity: Int

    var body: some View {
        Label("\(count) / \(capacity)", systemImage: "person.2.fill")
            .font(.subheadline.weight(.medium)).monospacedDigit()
            .foregroundStyle(count < capacity ? NexusTheme.secondary : NexusTheme.gold)
            .accessibilityLabel("\(count) of \(capacity) seats filled")
    }
}
