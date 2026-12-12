import SwiftUI

struct ProfileView: View {
    let model: CommunityViewModel
    @State private var editing = false

    var body: some View {
        Group {
            if let message = model.loadError {
                CommunityLoadError(message: message, retry: model.refresh)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        NexusCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Label(model.favouriteGameNames.joined(separator: " · "), systemImage: "gamecontroller.fill")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(NexusTheme.accent)
                                Text("@\(model.profile.username)")
                                    .font(.largeTitle.bold())
                                    .foregroundStyle(NexusTheme.text)
                                    .accessibilityAddTraits(.isHeader)
                                if !model.profile.biography.isEmpty {
                                    Text(model.profile.biography).foregroundStyle(NexusTheme.secondary)
                                }
                                Button {
                                    editing = true
                                } label: {
                                    Label("Edit profile", systemImage: "pencil")
                                }
                                .buttonStyle(.bordered)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        NexusCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Matchmaking preferences").font(.headline)
                                LabeledContent("Gaming rank", value: model.profile.rank.rawValue)
                                LabeledContent("Language", value: model.profile.preferredLanguage.rawValue)
                                LabeledContent("Play style", value: model.profile.playStyle.rawValue)
                            }
                        }

                        NexusCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Local activity").font(.headline)
                                LabeledContent("Favourite games") {
                                    Text("\(model.profile.favouriteGames.count)").foregroundStyle(NexusTheme.gold)
                                }
                                LabeledContent("Squads joined") {
                                    Text("\(model.snapshot.joinedIDs.count)").foregroundStyle(NexusTheme.gold)
                                }
                            }
                        }
                    }
                    .padding()
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                .background(NexusTheme.background)
            }
        }
        .navigationTitle("Gamer profile")
        .onAppear(perform: model.refresh)
        .sheet(isPresented: $editing) { ProfileEditor(model: model) }
    }
}

struct CommunityLoadError: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Community data unavailable", systemImage: "externaldrive.badge.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            Button("Try again", action: retry)
        }
    }
}

private struct ProfileEditor: View {
    @Environment(\.dismiss) private var dismiss
    let model: CommunityViewModel
    @State private var draft: GamerProfile
    @State private var problem: String?
    @State private var confirmingDiscard = false

    init(model: CommunityViewModel) {
        self.model = model
        _draft = State(initialValue: model.profile)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Gamer identity") {
                    TextField("Username", text: $draft.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Biography", text: $draft.biography, axis: .vertical)
                        .lineLimit(2...5)
                    Text("\(draft.biography.count) / 180 characters").font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Favourite games") {
                    ForEach(CommunityGame.allCases, id: \.self) { game in
                        Toggle(game.rawValue, isOn: Binding(
                            get: { draft.favouriteGames.contains(game) },
                            set: { selected in
                                if selected { draft.favouriteGames.insert(game) }
                                else { draft.favouriteGames.remove(game) }
                            }
                        ))
                    }
                }
                Section("Matchmaking preferences") {
                    Picker("Gaming rank", selection: $draft.rank) {
                        ForEach(CommunityRank.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Language", selection: $draft.preferredLanguage) {
                        ForEach(CommunityLanguage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Play style", selection: $draft.playStyle) {
                        ForEach(PlayStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
            }
            .navigationTitle("Edit profile")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(draft != model.profile)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if draft == model.profile { dismiss() } else { confirmingDiscard = true }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do {
                            try model.saveProfile(draft)
                            dismiss()
                        } catch {
                            problem = error.localizedDescription
                        }
                    }
                }
            }
            .confirmationDialog("Discard these profile edits?", isPresented: $confirmingDiscard,
                                titleVisibility: .visible) {
                Button("Discard edits", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
            .alert("Could not save profile", isPresented: Binding(
                get: { problem != nil }, set: { if !$0 { problem = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
        }
    }
}
