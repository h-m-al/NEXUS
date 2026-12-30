import Foundation
import SwiftUI

struct LoungeListView: View {
    let model: CommunityViewModel
    var preferences: NexusPreferences? = nil
    @Environment(StudioLocalVoice.self) private var desk
    @State private var search = ""
    @State private var composing = false

    var body: some View {
        let rooms = model.availableRooms(using: preferences ?? model.preferences)
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = rooms.filter {
            term.isEmpty || $0.room.title.localizedCaseInsensitiveContains(term) ||
            $0.room.game.rawValue.localizedCaseInsensitiveContains(term)
        }
        Group {
            if let error = model.loadError {
                CommunityLoadError(message: error, retry: model.refresh)
            } else if !model.hasLoaded {
                ProgressView("Loading community")
            } else {
                List {
                    Section {
                        Button("Create a room", systemImage: "plus.circle") { composing = true }
                            .frame(minHeight: 44).accessibilityIdentifier("lounge.createLocal")
                    } footer: {
                        Text("Local demo · Open a room, then tap Join local room. You can check your mic here. Audio stays on this device.")
                    }
                    if filtered.isEmpty {
                        ContentUnavailableView.search(text: search)
                    } else {
                        Section("Available to you") {
                            ForEach(filtered) { recommendation in
                                let room = recommendation.room
                                let active = desk.session?.roomID == room.id
                                NavigationLink {
                                    LoungeDetailView(model: model, room: room)
                                } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(room.title).font(.headline)
                                        Text([room.game.rawValue, room.language.rawValue, room.access.rawValue].joined(separator: " · "))
                                            .font(.subheadline).foregroundStyle(NexusTheme.secondary)
                                        if !recommendation.match.reasons.isEmpty {
                                            Text(recommendation.match.reasons.joined(separator: " · "))
                                                .font(.caption).foregroundStyle(NexusTheme.accent)
                                        }
                                        Label(active ? "Return to room" : "Open room", systemImage: active ? "waveform" : "headphones")
                                            .font(.subheadline.bold()).foregroundStyle(NexusTheme.accent)
                                            .padding(.top, 3)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                                    .padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .accessibilityIdentifier("lounge.preview." + room.id)
                                .accessibilityHint(active ? "Return to your current room." : "See room details before joining muted.")
                                .listRowBackground(NexusTheme.surface)
                            }
                        }
                    }
                }
            }
        }
        .nexusReadingColumn()
        .safeAreaPadding(.bottom, 16)
        .navigationTitle("Voice lounges")
        .searchable(text: $search, prompt: "Room or game")
        .onAppear(perform: model.refresh)
        .refreshable { model.refresh() }
        .studioSheet(isPresented: $composing) { LoungeComposer(model: model) }
    }
}

private struct LoungeComposer: View {
    let model: CommunityViewModel
    @State private var title = ""
    @State private var game: CommunityGame = .rocketLeague
    @State private var language: CommunityLanguage = .english
    @State private var capacity = 4
    @State private var invitedOnly = false
    @State private var invitePeer = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Room") {
                    TextField("Room name", text: $title)
                    Picker("Game", selection: $game) {
                        ForEach(CommunityGame.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Language", selection: $language) {
                        ForEach(CommunityLanguage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Stepper("Seats: \(capacity)", value: $capacity, in: 1...16)
                }
                Section("Access") {
                    Toggle("Invite only", isOn: $invitedOnly)
                    if invitedOnly {
                        Toggle("Invite the \(peer) demo persona", isOn: $invitePeer)
                    }
                }
                if let problem { Text(problem).foregroundStyle(NexusTheme.danger) }
            }
            .nexusReadingColumn()
            .navigationTitle("Create room")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        do {
                            let room = try LoungeRoom.make(title: title, game: game, language: language,
                                capacity: capacity, owner: model.personaID, access: invitedOnly ? .invited : .open,
                                invited: invitedOnly && invitePeer ? [peer] : [])
                            try model.createRoom(room)
                            dismiss()
                        } catch { problem = error.localizedDescription }
                    }
                }
            }
            .onAppear {
                game = model.profile.favouriteGames.sorted { $0.rawValue < $1.rawValue }.first ?? .rocketLeague
                language = model.profile.preferredLanguage
            }
        }
    }

    private var peer: String { model.personaID == "player" ? "coach" : "player" }
}
