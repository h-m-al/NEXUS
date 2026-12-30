import Foundation
import SwiftUI
import PhotosUI

@MainActor
struct FirebaseGamerProfileForm: View {
    let model: FirebaseWorkspaceModel
    let uid: String
    let openMessages: (String) -> Void
    let reportPlayer: (String, String) -> Void
    @State private var saved: FirebaseGamerCards.Saved?
    @State private var preferences: PrivatePreferencesRecord?
    @State private var draft = GamerCard()
    @State private var share = false
    @State private var audience: FriendPrivacy?
    @Environment(\.scenePhase) private var phase
    @State private var editing = false
    @State private var discarding = false
    @State private var saving = false
    @State private var editorIssue: String?
    @State private var lookupID = UUID()

    private var dirty: Bool {
        draft != (saved?.card ?? GamerCard()) || share != (saved != nil && preferences?.discoverable == true)
    }
    @State private var selection: PhotosPickerItem?
    @State private var readingPhoto = false
    @State private var photoIssue: String?
    @State private var target = ""
    @State private var found: FirebaseGamerCards.Saved?
    @State private var foundUID: String?
    @State private var samples: [FirebaseCommunityHighlights.ProfileHighlight] = []

    private var cards: FirebaseGamerCards { FirebaseGamerCards(account: model.account) }

    var body: some View {
        Section("Gamer profile") {
            if let preferences {
                if saved == nil {
                    StudioHeading(symbol: "person.crop.circle", eyebrow: "Your player identity",
                        title: "Make it yours", detail: "Choose a handle, a game and who can see them. Match preferences stay private.")
                }
                if let saved {
                    GamerCardSummary(card: saved.card)
                    if model.account.identity?.isCoach == true { PublicCoachAchievements(account: model.account, uid: uid) }
                    Label(preferences.discoverable ? sharingInfo : "Only you can see this profile",
                          systemImage: preferences.discoverable ? "person.2" : "lock")
                }
                Button(saved == nil ? "Create profile" : "Edit profile") {
                    draft = saved?.card ?? GamerCard()
                    share = saved != nil && preferences.discoverable
                    selection = nil; photoIssue = nil; editorIssue = nil; editing = true
                }
                .buttonStyle(StudioAction()).accessibilityIdentifier("profile.edit")
            }
            if !editing {
                NavigationLink("My activity") { PlayerActivityView(model: model, viewer: uid) }
                Button("Reload profile") { model.perform { try await load(); return nil } }
            }
        }
        .listRowBackground(NexusTheme.surface)
        .studioSheet(isPresented: $editing) { editor }
        .task(id: phase == .active) {
            guard phase == .active else { return }
            if preferences == nil {
                model.perform { try await load(); return nil }
            } else {
                await refreshAudience()
            }
        }
        .onChange(of: phase) { _, current in if current != .active { clearSharedProfile() } }
        .onChange(of: model.identity?.userID) { _, _ in clearSharedProfile() }
        .onDisappear { clearSharedProfile() }
        Section("Find a player") {
            TextField("Player account ID", text: $target).textInputAutocapitalization(.never).autocorrectionDisabled()
                .onChange(of: target) { _, _ in clearSharedProfile() }
            Button("View shared profile") {
                let id = target.trimmingCharacters(in: .whitespacesAndNewlines)
                clearSharedProfile()
                let request = lookupID
                model.perform {
                    guard let card = try await cards.read(id) else { throw CaseServiceIssue.invalidInput("No shared profile found.") }
                    guard !Task.isCancelled, target.trimmingCharacters(in: .whitespacesAndNewlines) == id, request == lookupID,
                          phase == .active, model.account.identity?.userID == uid else { return nil }
                    found = card; foundUID = id
                    return nil
                }
            }
            .disabled(!FirebaseIdentityService.validUID(target.trimmingCharacters(in: .whitespacesAndNewlines)))
            .accessibilityHint("Enter the ID shown on the other player’s profile.")
            .accessibilityIdentifier("profile.lookup")
            if let found, let id = foundUID, phase == .active, model.identity?.userID == uid {
                Button("Close shared profile", systemImage: "xmark.circle") {
                    clearSharedProfile()
                }.accessibilityIdentifier("profile.close")

                VStack(alignment: .leading, spacing: 10) {
                    GamerCardSummary(card: found.card)
                    if !samples.isEmpty {
                        Divider()
                        Label("Published highlights", systemImage: "film")
                            .font(.headline).accessibilityAddTraits(.isHeader)
                        ForEach(samples) { clip in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(clip.title).font(.subheadline.weight(.medium))
                                Text(clip.game).font(.caption).foregroundStyle(NexusTheme.secondary)
                            }.accessibilityElement(children: .combine)
                        }
                    }
                }
                .task(id: lookupID) { await refreshSharedProfile(id, request: lookupID) }
                .onDisappear { samples = [] }
                PublicCoachAchievements(account: model.account, uid: id)
                if id != uid {
                    if FirebaseDirectMessages.canAddress(id, from: uid) {
                        Button("Message player", systemImage: "bubble.left") { openMessages(id) }
                            .accessibilityIdentifier("profile.message")
                        InvitePlayerButton(model: model, peer: id).id(id)
                    }
                    Button("Report player", systemImage: "flag") { reportPlayer(id, found.card.handle) }
                }
            }
        }
    }

    private func clearSharedProfile() {
        lookupID = UUID()
        found = nil
        foundUID = nil
        samples = []
    }

    private func refreshSharedProfile(_ id: String, request: UUID) async {
        let service = FirebaseCommunityHighlights(account: model.account)
        while !Task.isCancelled && request == lookupID && foundUID == id {
            guard phase == .active, model.account.identity?.userID == uid else { clearSharedProfile(); return }
            let clips = try? await service.profileHighlights(owner: id)
            guard !Task.isCancelled, request == lookupID, foundUID == id else { return }
            if clips == nil { samples = [] }
            // The profile may have been hidden or blocked while the query was in flight.
            let latest = try? await cards.read(id)
            guard !Task.isCancelled, request == lookupID, foundUID == id else { return }
            guard let latest, phase == .active, model.account.identity?.userID == uid else {
                clearSharedProfile()
                return
            }
            found = latest
            samples = clips ?? []
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
        }
    }

    private var editor: some View {
        NavigationStack {
            Form {
                Section {
                    StudioHeading(symbol: share ? "person.2" : "lock.fill", eyebrow: share ? "Shared profile" : "Private profile",
                        title: draft.handle.isEmpty ? "Choose a handle" : "@" + draft.handle,
                        detail: "Only share a photo and details you’re comfortable showing to other players.")
                }
                Section("Gamer identity") {
                    AvatarPortrait(data: draft.avatarJPEG, name: draft.handle)
                    PhotosPicker("Choose profile photo", selection: $selection, matching: .images)
                    if draft.avatarJPEG != nil { Button("Remove photo") { selection = nil; draft.avatarJPEG = nil } }
                    if readingPhoto { ProgressView("Reading photo") }
                    if let photoIssue { Text(photoIssue).foregroundStyle(NexusTheme.danger) }
                    TextField("Gamer handle", text: $draft.handle).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if !draft.handle.isEmpty && !draft.validHandle {
                        Label("Use 3–20 letters, numbers or underscores.", systemImage: "info.circle").font(.footnote)
                    }
                    TextField("Bio", text: $draft.bio, axis: .vertical).lineLimit(2...5)
                    Text("\(draft.bio.unicodeScalars.count) / 180").font(.caption.monospacedDigit())
                        .foregroundStyle(draft.bio.unicodeScalars.count > 180 ? NexusTheme.danger : NexusTheme.secondary)
                    Picker("Featured game", selection: $draft.featuredGame) {
                        Text("Don’t show").tag(String?.none)
                        ForEach(CommunityGame.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0.rawValue)) }
                    }
                    Picker("Rank", selection: $draft.rank) { ForEach(CommunityRank.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) } }
                    Picker("Language", selection: $draft.language) { ForEach(CommunityLanguage.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) } }
                    Picker("Play style", selection: $draft.style) { ForEach(PlayStyle.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) } }
                    Toggle("Share my gamer profile", isOn: $share)
                    Text("Your featured game is optional. Rank is self-reported. Your private match preferences stay separate.")
                        .font(.footnote).foregroundStyle(NexusTheme.secondary)
                    if share { Label(sharingInfo, systemImage: "person.2").font(.footnote) }
                }
                if let editorIssue {
                    Section {
                        Label(editorIssue, systemImage: "exclamationmark.circle").foregroundStyle(NexusTheme.danger)
                        Text("Your edits are here. Retry, or cancel and reload your saved profile before editing again.")
                            .font(.footnote)
                    }
                }
                Section {
                    if saving { ProgressView("Checking saved profile") }
                    Button(editorIssue == nil ? "Save profile" : "Retry saving", action: save)
                        .buttonStyle(StudioAction()).accessibilityIdentifier("profile.save")
                        .disabled(readingPhoto || !dirty || !draft.validHandle || draft.bio.unicodeScalars.count > 180)
                }
            }
            .nexusReadingColumn(maximum: 620).scrollDismissesKeyboard(.interactively)
            .disabled(saving)
            .navigationTitle("Edit profile").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if dirty { discarding = true } else { selection = nil; editing = false }
                    }.disabled(saving)
                }
            }
            .confirmationDialog("Discard unsaved profile changes?", isPresented: $discarding, titleVisibility: .visible) {
                Button("Discard edits", role: .destructive) { selection = nil; editing = false }
                Button("Keep editing", role: .cancel) {}
            }
            .task(id: selection) {
                guard let selection else { readingPhoto = false; return }
                readingPhoto = true; photoIssue = nil
                defer { if !Task.isCancelled { readingPhoto = false } }
                do {
                    guard let photo = try await selection.loadTransferable(type: AvatarTransfer.self) else { throw CommunityError.invalidPhoto }
                    try Task.checkCancellation()
                    draft.avatarJPEG = photo.jpeg
                } catch { if !Task.isCancelled { photoIssue = error.localizedDescription } }
            }
        }
        .interactiveDismissDisabled(saving || dirty)
    }

    private func save() {
        guard !saving, !readingPhoto, let preferences, uid == model.account.identity?.userID else { return }
        let card = draft, visibility = share
        saving = true; editorIssue = nil
        Task {
            defer { saving = false }
            do {
                try await cards.save(card, share: visibility, previous: saved, preferences: preferences)
                try await load()
                guard uid == model.account.identity?.userID else { return }
                selection = nil; editing = false
            } catch IdentityIssue.signInAgain { model.endSession() }
            catch { editorIssue = error.localizedDescription }
        }
    }

    private var sharingInfo: String {
        guard let audience else { return "Check your sharing limits in Friends and privacy." }
        return audience.profile ? "Shared with friends only" : "Shared with unblocked players who have your ID"
    }

    private func refreshAudience() async {
        // The friends-only limit is stored separately from profile visibility.
        // Never retain an earlier audience when the new limit cannot be read.
        audience = nil
        let value = try? await FirebaseDirectMessages(account: model.account, viewer: uid).friendPrivacy()
        guard !Task.isCancelled, model.account.identity?.userID == uid else { return }
        audience = value
    }

    private func load() async throws {
        audience = nil
        let record = try await cards.read(uid)
        let prefs = try await FirebasePrivatePreferences(account: model.account).load()
        try Task.checkCancellation()
        guard prefs.uid == uid, model.account.identity?.userID == uid else { throw IdentityIssue.signInAgain }
        saved = record; preferences = prefs
        await refreshAudience()
    }

}

struct GamerCardSummary: View {
    let card: GamerCard
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let header = size >= .xxLarge
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
            header {
                AvatarPortrait(data: card.avatarJPEG, name: card.handle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("@" + card.handle)
                        .font(.title2.weight(.bold)).foregroundStyle(NexusTheme.text)
                        .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    if let game = card.featuredGame {
                        Label(game, systemImage: "gamecontroller")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(NexusTheme.accent)
                    }
                }
            }
            if !card.bio.isEmpty { Text(card.bio).fixedSize(horizontal: false, vertical: true) }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                attribute("Rank (self-reported)", value: card.rank)
                attribute("Language", value: card.language)
                attribute("Play style", value: card.style)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }

    private func attribute(_ name: String, value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text(name).foregroundStyle(NexusTheme.secondary).fixedSize()
                Spacer(minLength: 0)
                Text(value).fontWeight(.medium).fixedSize()
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(name).foregroundStyle(NexusTheme.secondary)
                Text(value).fontWeight(.medium)
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}
