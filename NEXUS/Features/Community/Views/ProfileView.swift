import Foundation
import SwiftUI
import PhotosUI
import UIKit

struct ProfileView: View {
    let model: CommunityViewModel
    let role: DemoRole
    var openSaved: (() -> Void)? = nil
    var openAchievements: (() -> Void)? = nil
    var openReports: (() -> Void)? = nil
    var openSettings: (() -> Void)? = nil
    @State private var editing = false
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorScheme) private var appearance

    private var roleIcon: String {
        switch role {
        case .player: "gamecontroller.fill"
        case .coach: "calendar"
        case .admin: "checkmark.shield"
        }
    }

    var body: some View {
        Group {
            if let message = model.loadError {
                VStack {
                    CommunityLoadError(message: message, retry: model.refresh)
                    if let openReports { reportsButton(openReports).padding() }
                }
            } else if !model.hasLoaded {
                ProgressView("Loading community")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        NexusCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Label(role.title + " · Local demo", systemImage: roleIcon)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NexusTheme.accent)
                                    .accessibilityIdentifier("demo.profile.role." + role.rawValue)
                                let layout = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                                    : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
                                layout {
                                    AvatarPortrait(data: model.profile.avatarJPEG, name: model.profile.username)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text("@\(model.profile.username)")
                                            .font(.title2.bold()).foregroundStyle(NexusTheme.text)
                                            .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                                        Label(model.favouriteGameNames.joined(separator: " · "), systemImage: "gamecontroller.fill")
                                            .font(.subheadline.weight(.medium)).foregroundStyle(NexusTheme.accent)
                                    }
                                }
                                if !model.profile.biography.isEmpty {
                                    Text(model.profile.biography).foregroundStyle(NexusTheme.text)
                                }
                                Button {
                                    editing = true
                                } label: {
                                    Label("Edit profile", systemImage: "pencil")
                                        .labelStyle(.titleAndIcon)
                                        .symbolRenderingMode(.monochrome)
                                        .font(.headline.bold())
                                        .foregroundStyle(appearance == .dark ? NexusTheme.background : NexusTheme.onAccent)
                                }
                                .buttonStyle(StudioAction())
                                .accessibilityLabel("Edit profile")
                                .accessibilityIdentifier("demo.profile.edit")
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if let openReports { reportsButton(openReports) }

                        if role == .admin {
                            NexusCard {
                                VStack(alignment: .leading, spacing: 10) {
                                    Label("Review tools", systemImage: "checkmark.shield")
                                        .font(.headline)
                                    Text("Use Reports to review evidence and record a decision. Verify is for coach applications.")
                                        .foregroundStyle(NexusTheme.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        } else {
                            NexusCard {
                                VStack(alignment: .leading, spacing: 12) {
                                    Label("Matchmaking preferences", systemImage: "person.2").font(.headline)
                                    Text("Used for suggestions on this device.").font(.footnote).foregroundStyle(NexusTheme.secondary)
                                    preference("Gaming rank", value: model.profile.rank.rawValue, id: "rank")
                                    preference("Language", value: model.profile.preferredLanguage.rawValue, id: "language")
                                    preference("Play style", value: model.profile.playStyle.rawValue, id: "style")
                                }
                            }

                            NexusCard {
                                VStack(alignment: .leading, spacing: 12) {
                                    Label("Local activity", systemImage: "chart.bar").font(.headline)
                                    detailRow("Favourite games", value: String(model.profile.favouriteGames.count), activity: true)
                                    detailRow("Squads joined", value: String(model.snapshot.joinedIDs.count), activity: true)
                                }
                            }
                        }
                        if openSaved != nil || openAchievements != nil || openSettings != nil {
                            VStack(spacing: 0) {
                                if let openSaved {
                                    profileLink("Saved highlights", icon: "bookmark", action: openSaved)
                                        .accessibilityIdentifier("demo.profile.saved")
                                }
                                if let openAchievements {
                                    if openSaved != nil { Divider() }
                                    profileLink("Achievements", icon: "medal", action: openAchievements)
                                }
                                if let openSettings {
                                    if openSaved != nil || openAchievements != nil { Divider() }
                                    profileLink("Privacy and settings", icon: "slider.horizontal.3", action: openSettings)
                                }
                            }
                            .padding(.horizontal, 16).nexusSurface()
                        }
                    }
                    .foregroundStyle(NexusTheme.text)
                    .padding()
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                // Keep the scroll viewport inside the native tab and voice accessory insets.
                .clipped()
                .padding(.bottom, 8)
                .background(NexusTheme.background)
            }
        }
        .navigationTitle(role.title + " profile")
        .toolbarBackground(NexusTheme.background, for: .navigationBar, .tabBar)
        .toolbarBackground(.visible, for: .navigationBar, .tabBar)
        .onAppear(perform: model.refresh)
        .studioSheet(isPresented: $editing) { ProfileEditor(model: model) }
    }

    private func preference(_ name: String, value: String, id: String) -> some View {
        detailRow(name, value: value)
            .accessibilityIdentifier("demo.profile.preference." + id)
    }

    private func detailRow(_ name: String, value: String, activity: Bool = false) -> some View {
        let stacked = type >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                             : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return layout {
            Text(verbatim: name)
                .foregroundStyle(NexusTheme.text)
                .fixedSize(horizontal: false, vertical: true)
            if !stacked { Spacer(minLength: 0) }
            Text(verbatim: value)
                .font(.body.weight(.semibold))
                .foregroundStyle(activity ? NexusTheme.gold : NexusTheme.text)
                .multilineTextAlignment(stacked ? .leading : .trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func profileLink(_ name: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 24).foregroundStyle(NexusTheme.accent)
                    .accessibilityHidden(true)
                Text(name).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.footnote.bold())
                    .foregroundStyle(NexusTheme.secondary).accessibilityHidden(true)
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(name)
    }

    private func reportsButton(_ open: @escaping () -> Void) -> some View {
        Button(action: open) {
            NexusCard {
                HStack(spacing: 12) {
                    Image(systemName: "flag.fill")
                        .foregroundStyle(NexusTheme.accent)
                        .frame(width: 36, height: 36)
                        .background(NexusTheme.raised, in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("My Reports").font(.headline).foregroundStyle(NexusTheme.text)
                        Text("Track reports and decisions").font(.subheadline).foregroundStyle(NexusTheme.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward").font(.footnote.bold())
                        .foregroundStyle(NexusTheme.secondary).accessibilityHidden(true)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("My Reports")
        .accessibilityHint("View your reports and decisions on this device")
        .accessibilityIdentifier("demo.profile.myReports")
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
                        .foregroundStyle(NexusTheme.secondary)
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
