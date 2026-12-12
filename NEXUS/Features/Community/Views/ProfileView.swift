import SwiftUI
import PhotosUI
import UIKit

struct ProfileView: View {
    let model: CommunityViewModel
    var openSaved: (() -> Void)? = nil
    var openAchievements: (() -> Void)? = nil
    var openSettings: (() -> Void)? = nil
    @State private var editing = false

    var body: some View {
        Group {
            if let message = model.loadError {
                CommunityLoadError(message: message, retry: model.refresh)
            } else if !model.hasLoaded {
                ProgressView("Loading community")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        NexusCard {
                            VStack(alignment: .leading, spacing: 12) {
                                AvatarPortrait(data: model.profile.avatarJPEG, name: model.profile.username)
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
                        if openSaved != nil || openAchievements != nil || openSettings != nil {
                            VStack(alignment: .leading, spacing: 12) {
                                if let openSaved { Button("Saved highlights", systemImage: "bookmark", action: openSaved) }
                                if let openAchievements { Button("Achievements", systemImage: "medal", action: openAchievements) }
                                if let openSettings { Button("Privacy and settings", systemImage: "slider.horizontal.3", action: openSettings) }
                            }
                            .buttonStyle(.bordered)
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
    @State private var base: GamerProfile
    @State private var draft: GamerProfile
    @State private var hasConflict = false
    @State private var problem: String?
    @State private var confirmingDiscard = false
    @State private var selection: PhotosPickerItem?
    @State private var readingPhoto = false

    init(model: CommunityViewModel) {
        self.model = model
        _base = State(initialValue: model.profile)
        _draft = State(initialValue: model.profile)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Profile photo") {
                    AvatarPortrait(data: draft.avatarJPEG, name: draft.username)
                    PhotosPicker(selection: $selection, matching: .images) {
                        Label("Choose photo", systemImage: "photo")
                    }
                    if readingPhoto { ProgressView("Preparing photo") }
                    if draft.avatarJPEG != nil {
                        Button("Remove photo", role: .destructive) {
                            selection = nil
                            draft.avatarJPEG = nil
                        }
                    }
                }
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
            .task(id: selection) {
                guard let selection else { readingPhoto = false; return }
                readingPhoto = true
                defer { if !Task.isCancelled { readingPhoto = false } }
                do {
                    let photo = try await selection.loadTransferable(type: AvatarTransfer.self)
                    try Task.checkCancellation()
                    guard let photo else { throw CommunityError.invalidPhoto }
                    draft.avatarJPEG = photo.jpeg
                } catch {
                    if !Task.isCancelled { problem = error.localizedDescription }
                }
            }
            .navigationTitle("Edit profile")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(draft != base)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if draft == base { dismiss() } else { confirmingDiscard = true }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do {
                            try model.saveProfile(draft, editing: base)
                            dismiss()
                        } catch CommunityError.profileChanged {
                            hasConflict = true
                        } catch {
                            problem = error.localizedDescription
                        }
                    }
                    .disabled(readingPhoto)
                }
            }
            .confirmationDialog("Discard these profile edits?", isPresented: $confirmingDiscard,
                                titleVisibility: .visible) {
                Button("Discard edits", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
            .confirmationDialog("This profile was edited in another window", isPresented: $hasConflict,
                                titleVisibility: .visible) {
                Button("Discard draft and load saved profile", role: .destructive) {
                    model.refresh()
                    if let error = model.loadError { problem = error; return }
                    selection = nil
                    base = model.profile
                    draft = base
                }
                Button("Keep editing", role: .cancel) {}
            } message: {
                Text("Both drafts changed the same field. Your edits are still here.")
            }
            .alert("Profile update unavailable", isPresented: Binding(
                get: { problem != nil }, set: { if !$0 { problem = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
        }
    }
}
