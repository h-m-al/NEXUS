import SwiftUI
import PhotosUI

@MainActor
struct FirebaseGamerProfileForm: View {
    let model: FirebaseWorkspaceModel
    let uid: String
    let openMessages: (String) -> Void
    @State private var saved: FirebaseGamerCards.Saved?
    @State private var preferences: PrivatePreferencesRecord?
    @State private var draft = GamerCard()
    @State private var share = false
    @State private var editing = false
    @State private var selection: PhotosPickerItem?
    @State private var readingPhoto = false
    @State private var photoIssue: String?
    @State private var target = ""
    @State private var found: FirebaseGamerCards.Saved?
    @State private var foundUID: String?

    private var cards: FirebaseGamerCards { FirebaseGamerCards(account: model.account) }

    var body: some View {
        Section("Gamer profile") {
            if editing {
                AvatarPortrait(data: draft.avatarJPEG, name: draft.handle)
                PhotosPicker("Choose profile photo", selection: $selection, matching: .images)
                if draft.avatarJPEG != nil { Button("Remove photo") { selection = nil; draft.avatarJPEG = nil } }
                if readingPhoto { ProgressView("Reading photo") }
                if let photoIssue { Text(photoIssue).foregroundStyle(NexusTheme.danger) }
                TextField("Gamer handle", text: $draft.handle).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Bio", text: $draft.bio, axis: .vertical).lineLimit(2...5)
                Picker("Rank", selection: $draft.rank) { ForEach(CommunityRank.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) } }
                Picker("Language", selection: $draft.language) { ForEach(CommunityLanguage.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) } }
                Picker("Play style", selection: $draft.style) { ForEach(PlayStyle.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) } }
                Toggle("Share profile with players who have my account ID", isOn: $share)
                Button("Save profile") {
                    guard let preferences else { return }
                    model.perform {
                        try await cards.save(draft, share: share, previous: saved, preferences: preferences)
                        try await load()
                        editing = false
                        return "Gamer profile saved."
                    }
                }.disabled(readingPhoto || draft.handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel editing") { editing = false }
            } else if let preferences {
                if let saved {
                    GamerCardSummary(card: saved.card)
                    if model.account.identity?.isCoach == true { PublicCoachAchievements(account: model.account, uid: uid) }
                    Label(preferences.discoverable ? "Shared with players who have your ID" : "Only you can see this profile",
                          systemImage: preferences.discoverable ? "person.2" : "lock")
                }
                Button(saved == nil ? "Create profile" : "Edit profile") {
                    draft = saved?.card ?? GamerCard()
                    share = saved != nil && preferences.discoverable
                    selection = nil; photoIssue = nil; editing = true
                }
            }
            Button("Reload profile") { model.perform { try await load(); editing = false; return nil } }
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
        .task { if preferences == nil { model.perform { try await load(); return nil } } }
        Section("Find a player") {
            TextField("Player account ID", text: $target).textInputAutocapitalization(.never).autocorrectionDisabled()
                .onChange(of: target) { _, _ in found = nil; foundUID = nil }
            Button("View shared profile") {
                let id = target.trimmingCharacters(in: .whitespacesAndNewlines)
                model.perform {
                    found = nil; foundUID = nil
                    guard let card = try await cards.read(id) else { throw CaseServiceIssue.invalidInput("No shared profile found.") }
                    found = card; foundUID = id
                    return nil
                }
            }.disabled(target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if let found, let id = foundUID {
                GamerCardSummary(card: found.card)
                PublicCoachAchievements(account: model.account, uid: id)
                if id != uid { Button("Message player", systemImage: "bubble.left") { openMessages(id) } }
            }
        }
    }

    private func load() async throws {
        let record = try await cards.read(uid)
        let prefs = try await FirebasePrivatePreferences(account: model.account).load()
        saved = record; preferences = prefs
    }

}

struct GamerCardSummary: View {
    let card: GamerCard
    var body: some View {
        AvatarPortrait(data: card.avatarJPEG, name: card.handle)
        Label("@" + card.handle, systemImage: "person.crop.circle").font(.title2.bold())
        if !card.bio.isEmpty { Text(card.bio) }
        LabeledContent("Rank", value: card.rank)
        LabeledContent("Language", value: card.language)
        LabeledContent("Play style", value: card.style)
    }
}
