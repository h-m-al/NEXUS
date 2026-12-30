import Foundation
import SwiftUI
import Observation

// Owned by the account desk, not a disappearing tab. Old account responses
// cannot populate a new account's feed. The offline demo has its own store.
@MainActor @Observable
final class FirebaseReelsSession {
    var savedOnly = false
    var game: String?
    var anchor: String?
    var savedAnchor: String?
    private(set) var positions = ReelPositions()
    var loaded = false
    var loading = false
    var loadIssue: String?
    var submitted = false
    var confirmations = 0
    private(set) var updates = HighlightUpdates()
    private(set) var order = HighlightOrder()
    private(set) var preferences = SquadPreferences()
    private(set) var published: [CommunityHighlight] = [] {
        didSet {
            originals = Dictionary(published.map { ($0.id, $0) }, uniquingKeysWith: { latest, _ in latest })
        }
    }
    private(set) var originals: [String: CommunityHighlight] = [:]
    private(set) var uploads: [CommunityHighlight] = []
    private(set) var savingMessage: String?
    @ObservationIgnored private var loadID = UUID()
    @ObservationIgnored private var refreshAfterWrite = false
    @ObservationIgnored private var owner: String?

    // The account desk normally creates a fresh session. Also discard the previous
    // snapshot here if a sign-out or account replacement races a refresh.
    private func bind(_ uid: String?) {
        guard owner != uid else { return }
        owner = uid
        loadID = UUID()
        refreshAfterWrite = false
        savedOnly = false
        game = nil
        anchor = nil
        savedAnchor = nil
        // An outgoing player can still hold the old history until its
        // view disappears. It must never write to the next user's history.
        positions.retain([])
        positions = ReelPositions()
        loaded = false
        loading = false
        submitted = false
        loadIssue = nil
        savingMessage = nil
        confirmations = 0
        updates = HighlightUpdates()
        order = HighlightOrder()
        preferences = SquadPreferences()
        published = []
        uploads = []
    }

    private var entries: [GamingHighlight] {
        guard loaded else { return [] }
        return published.map(\.entry) + LocalHighlightRepository.catalog
    }
    private var ranked: [RankedHighlight] {
        RankedHighlight.feed(entries, interactions: updates.reactions,
                             preferences: preferences.matching, savedOnly: false)
    }
    var visible: [RankedHighlight] {
        order.items(ranked).filter {
            (game == nil || game == $0.entry.game) && (!savedOnly || updates.reactions.saved.contains($0.id))
        }
    }

    func refresh(_ account: FirebaseIdentityService, polling: Bool = false) async {
        guard !Task.isCancelled else { return }
        bind(account.identity?.userID)
        guard let uid = account.identity?.userID else { return }
        if updates.pending != nil {
            if !polling { refreshAfterWrite = true }
            return
        }
        guard (!polling || (loaded && !loading)), let token = updates.beginRead() else { return }
        let request = UUID()
        loadID = request
        if !polling { loading = true }
        defer { if loadID == request { loading = false } }
        let service = FirebaseCommunityHighlights(account: account)
        do {
            // Always poll the moderation result, even when video is playing.
            let publicClips = try await service.approved()
            try Task.checkCancellation()
            guard owner == uid, uid == account.identity?.userID, token == updates.revision else { return }
            // Revoke removed items immediately. Do not keep playing them while
            // waiting for a separate request for the owner's upload history.
            let allowed = publicClips.filter { $0.status == "approved" }
            let allowedIDs = Set(allowed.map(\.id))
            let revoked = published.contains { !allowedIDs.contains($0.id) }
            if revoked {
                published.removeAll { !allowedIDs.contains($0.id) }
                positions.retain(Set(entries.map(\.id)))
            }
            let mine = try await service.mine()
            var profile = preferences
            var flags = updates.reactions
            if !polling {
                profile = try await FirebasePrivatePreferences(account: account).load().squad
                flags = try await FirebaseHighlightReactions(account: account).load()
            }
            try Task.checkCancellation()
            guard owner == uid, uid == account.identity?.userID, updates.accept(flags, revision: token) else { return }
            if !polling { preferences = profile }
            let changed = published != allowed || !loaded
            if changed { published = allowed }
            if uploads != mine { uploads = mine }
            if !loaded { loaded = true }
            if !polling || changed || revoked {
                order.reconcile(ranked)
            }
            let available = Set(entries.map(\.id))
            positions.retain(available)
            if let savedAnchor, !available.contains(savedAnchor) { self.savedAnchor = nil }
            if let anchor, !available.contains(anchor) { self.anchor = nil }
            loadIssue = nil
            if !mine.contains(where: { $0.status == "pending" }) { submitted = false }
        } catch {
            guard !Task.isCancelled, uid == account.identity?.userID, token == updates.revision else { return }
            // Fail closed for playable community media when access cannot be verified.
            loaded = false
            positions.retain([])
            published = []
            uploads = []
            loadIssue = (error as? CaseServiceIssue) == .denied
                ? "This account can’t access these highlights."
                : "Couldn’t refresh highlights. Check your connection and retry."
        }
    }

    func submit(_ change: HighlightChange, account: FirebaseIdentityService) {
        guard loaded, !loading, let uid = account.identity?.userID, owner == uid,
              entries.contains(where: { $0.id == change.id }),
              let request = updates.begin(change) else { return }
        if updates.failed == change { savingMessage = nil }
        Task {
            guard owner == uid, account.identity?.userID == uid, updates.pending == request else { return }
            do {
                try await FirebaseHighlightReactions(account: account)
                    .set(change.action, to: change.selected, clipID: change.id)
                guard uid == account.identity?.userID, updates.complete(request, success: true) else { return }
                if change.action == .save { confirmations += 1 }
            } catch {
                guard uid == account.identity?.userID, updates.complete(request, success: false) else { return }
                savingMessage = (error as? CaseServiceIssue) == .denied
                    ? "Permission denied. Check your account before retrying."
                    : "Couldn’t confirm this change. Retry or refresh to check."
            }
            if refreshAfterWrite {
                refreshAfterWrite = false
                await refresh(account)
            }
        }
    }
}

@MainActor
struct FirebaseHighlightsForm: View {
    let model: FirebaseWorkspaceModel
    @Bindable var state: FirebaseReelsSession
    let findTeam: (CommunityGame) -> Void
    let openRoom: (String) -> Void
    let openMessages: (String) -> Void
    let report: (String, String?, String) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.nexusQuietMotion) private var quiet
    @Environment(\.nexusDefaultClipMute) private var defaultMute
    private struct Destination: Identifiable {
        let clip: GamingHighlight
        let sharing: Bool
        var id: String { (sharing ? "share-" : "comments-") + clip.id }
    }
    @State private var destination: Destination?
    @State private var muted = true
    @State private var playback = ClipPlayback()
    @State private var shown = false
    private var service: FirebaseCommunityHighlights { .init(account: model.account) }
    private var active: Bool { shown && scenePhase == .active && destination == nil }
    private var locked: Bool { state.loading || state.updates.pending != nil }

    var body: some View {
        let clips = state.visible
        VStack(spacing: 0) {
            Picker("Show highlights", selection: $state.savedOnly) {
                Text("For you").tag(false)
                Text("Saved").tag(true)
            }.nexusSelection().padding(.horizontal).padding(.bottom, 8)
            if let selected = state.game {
                HStack {
                    Label(selected, systemImage: "gamecontroller").font(.subheadline.bold())
                    Spacer()
                    Button("Clear", systemImage: "xmark.circle.fill") { state.game = nil }
                        .frame(minHeight: 44).accessibilityLabel("Clear game filter")
                }.padding(.horizontal)
            }
            if let issue = state.loadIssue {
                ContentUnavailableView {
                    Label("Highlights unavailable", systemImage: "wifi.exclamationmark")
                } description: { Text(issue) } actions: {
                    Button("Try again", action: reload).disabled(locked)
                }
            } else if !state.loaded {
                ProgressView("Loading highlights").frame(maxHeight: .infinity)
            } else {
                StudioReelDeck(anchor: state.savedOnly ? $state.savedAnchor : $state.anchor) {
                    if state.submitted {
                        Label("Submitted for review. Check My uploads for the decision.", systemImage: "checkmark.circle.fill")
                            .font(.callout).foregroundStyle(NexusTheme.accent)
                    }
                    if clips.isEmpty && state.game != nil {
                        ContentUnavailableView {
                            Label("No matches for this game", systemImage: "gamecontroller")
                        } description: { Text("Clear the filter to see your other highlights.") }
                        actions: { Button("Show all games") { state.game = nil } }
                    } else if clips.isEmpty {
                        ContentUnavailableView {
                            Label("No saved highlights", systemImage: "bookmark")
                        } description: { Text("Save a play from For you to revisit it here.") }
                        actions: { Button("Browse highlights") { state.savedOnly = false } }
                    }
                    ForEach(clips) { result in
                        card(result, original: state.originals[result.id]).id(result.id)
                    }
                }
                .refreshable { await state.refresh(model.account) }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Picker("Game", selection: $state.game) {
                        Text("All games").tag(String?.none)
                        ForEach(FirebaseCommunityHighlights.games, id: \.self) { game in Text(game).tag(Optional(game)) }
                    }
                } label: {
                    Label("Filter by game", systemImage: state.game == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }.accessibilityValue(state.game ?? "All games")
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if state.loading {
                    ProgressView().controlSize(.small).accessibilityLabel("Refreshing highlights")
                } else {
                    Button("Refresh highlights", systemImage: "arrow.clockwise", action: reload)
                        .disabled(locked)
                }
                NavigationLink {
                    CommunityUploadHistory(service: service, state: state, submitted: afterUpload)
                } label: {
                    Label("My uploads", systemImage: state.uploads.contains(where: { $0.status == "pending" })
                          ? "clock.badge.checkmark" : "tray.full")
                }.accessibilityIdentifier("reels.uploads")
                NavigationLink { CommunityClipComposer(service: service, completed: afterUpload) } label: {
                    Label("Upload clip", systemImage: "square.and.arrow.up")
                }.accessibilityIdentifier("reels.upload")
            }
        }
        .onChange(of: state.game) { _, _ in state.anchor = nil; state.savedAnchor = nil; playback.stop() }
        .onChange(of: state.savedOnly) { _, _ in playback.stop() }
        .onChange(of: playback.selection) { previous, next in
            if previous != next && defaultMute { muted = true }
        }
        .onChange(of: clips.map(\.id)) { _, ids in playback.retain(available: Set(ids)) }
        .onChange(of: active) { _, focused in if !focused { playback.stop() } }
        .onChange(of: StudioMediaFocus.shared.voiceActive) { _, voice in
            if voice { playback.stop(); muted = true }
        }
        .onChange(of: defaultMute, initial: true) { _, value in muted = value }
        .onAppear { shown = true }
        .onDisappear { shown = false; playback.stop() }
        .sensoryFeedback(.success, trigger: state.confirmations)
        .task(id: active) {
            guard active else { return }
            await state.refresh(model.account)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                await state.refresh(model.account, polling: true)
            }
        }
        .studioSheet(item: $destination) { item in
            NavigationStack {
                Group {
                    if item.sharing {
                        HighlightShareForm(model: model, clip: item.clip) { peer in
                            destination = nil
                            openMessages(peer)
                        }
                    } else {
                        CommunityDiscussion(service: service, clip: item.clip) { subject, author, title in
                            destination = nil
                            report(subject, author, title)
                        }
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { destination = nil } } }
            }
        }
    }

    private func card(_ result: RankedHighlight, original: CommunityHighlight?) -> some View {
        let clip = result.entry
        let saved = state.updates.reactions.saved.contains(clip.id)
        let liked = state.updates.reactions.liked.contains(clip.id)
        let pending = state.updates.pending?.change
        let canReport = original == nil || original?.owner != model.account.identity?.userID
        return HighlightCard(result: result, canReport: canReport, reportAction: {
            guard original == nil || original?.owner != model.account.identity?.userID else { return }
            playback.stop()
            report(clip.id, original?.owner, clip.title)
        }, shareInInbox: { discuss(clip, sharing: true) }) {
            media(clip, uploaded: original != nil)
        } creator: {
            if let original {
                NavigationLink {
                    HighlightCreatorCard(model: model, owner: original.owner, message: openMessages)
                } label: {
                    Label("Creator profile", systemImage: "person.crop.circle")
                        .frame(minHeight: 44).contentShape(.rect)
                }
            } else {
                Label(clip.creator + " · Editorial", systemImage: "play.rectangle")
                    .foregroundStyle(NexusTheme.secondary)
            }
        } actions: {
            Button {
                state.submit(.init(id: clip.id, action: .like, selected: !liked), account: model.account)
            } label: {
                Group {
                    if pending?.id == clip.id && pending?.action == .like { ProgressView().controlSize(.small) }
                    else { ReelActionLabel(title: liked ? "Unlike" : "Like", symbol: liked ? "heart.fill" : "heart") }
                }
                    .frame(minWidth: 44, minHeight: 44)
                    .foregroundStyle(liked ? NexusTheme.danger : NexusTheme.text)
                    .animation(reduceMotion || quiet ? nil : .easeOut(duration: 0.18), value: liked)
            }
            .disabled(locked)
            .accessibilityLabel((liked ? "Unlike " : "Like ") + clip.title)
            .accessibilityAddTraits(liked ? .isSelected : [])
            .accessibilityIdentifier("clip.like." + clip.id)
            .accessibilityValue(pending?.id == clip.id && pending?.action == .like ? "Saving" : liked ? "Liked" : "Off")
            SaveHighlightButton(clip: clip, saved: saved, pending: pending?.id == clip.id && pending?.action == .save) {
                state.submit(.init(id: clip.id, action: .save, selected: !saved), account: model.account)
            }.disabled(locked)
            if original?.allowComments != false {
                Button { discuss(clip, sharing: false) } label: {
                    ReelActionLabel(title: "Discuss", symbol: "bubble.left")
                }
                .accessibilityIdentifier("clip.discuss." + clip.id)
            }
        } footer: {
            if let change = state.updates.failed, change.id == clip.id, let message = state.savingMessage {
                Label(message, systemImage: "exclamationmark.circle").foregroundStyle(NexusTheme.danger).font(.callout)
                Button("Retry change") { state.submit(change, account: model.account) }.disabled(locked)
            }
            if let game = CommunityGame(rawValue: clip.game) {
                FindTeamButton(game: game) {
                    if state.savedOnly { state.savedAnchor = clip.id }
                    else { state.anchor = clip.id }
                    playback.stop()
                    findTeam(game)
                }
            }
            if let original, original.lounge != nil {
                HighlightLoungeLink(service: service, clip: original) { room in playback.stop(); openRoom(room) }
            }
        }
        .onScrollVisibilityChange(threshold: 0.2) { visible in if !visible { playback.stop(clip.id) } }
    }

    @ViewBuilder private func media(_ clip: GamingHighlight, uploaded: Bool) -> some View {
        if !uploaded {
            TacticalClipView(assetID: clip.id, title: clip.title, active: active,
                             selected: playback.selection == clip.id, muted: $muted,
                             activate: { playback.play(clip.id) }, bundledPlaybackOnly: model.account.configuration.isEmulator,
                             positions: state.positions)
        } else if StudioMediaFocus.shared.voiceActive {
            Label("Playback paused for voice", systemImage: "headphones")
                .foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 114)
        } else if playback.selection == clip.id && active {
            UploadedClipPlayer(account: model.account, id: clip.id, active: active, muted: $muted, positions: state.positions)
                .onScrollVisibilityChange(threshold: 0.45) { if !$0 { playback.stop(clip.id) } }
        } else {
            Button { playback.play(clip.id) } label: {
                Rectangle().fill(NexusTheme.raised.gradient).aspectRatio(1.6, contentMode: .fit)
                    .overlay {
                        VStack(spacing: 10) {
                            Image(systemName: "play.circle.fill").font(.system(size: 48))
                            Text("Play highlight").font(.headline)
                        }.foregroundStyle(NexusTheme.accent)
                    }
            }
            .accessibilityLabel("Play highlight " + clip.title)
            .accessibilityIdentifier("media.play." + clip.id)
        }
    }

    private func discuss(_ clip: GamingHighlight, sharing: Bool) {
        playback.stop()
        destination = Destination(clip: clip, sharing: sharing)
    }

    private func afterUpload() { state.submitted = true; reload() }
    private func reload() { Task { await state.refresh(model.account) } }
}

@MainActor
private struct CommunityDiscussion: View {
    let service: FirebaseCommunityHighlights
    let clip: GamingHighlight
    let report: (String, String?, String) -> Void
    @State private var comments: [CommunityComment] = []
    @State private var deleting: CommunityComment?
    @State private var bodyText = ""
    @State private var requestID = UUID()
    @State private var errorText: String?
    @State private var busy = false

    var body: some View {
        Form {
            Section(clip.title) {
                if !busy && comments.isEmpty && errorText == nil { Text("Start the discussion.") }
                let names = CommunityComment.displayNames(comments, viewer: service.account.identity?.userID)
                ForEach(comments) { comment in
                    VStack(alignment: .leading) {
                        Text(names[comment.author] ?? "Player").font(.subheadline.weight(.semibold))
                            .foregroundStyle(NexusTheme.accent)
                        Text(comment.body)
                    }
                    if comment.author == service.account.identity?.userID {
                        Button("Delete my comment", role: .destructive) { deleting = comment }
                    } else {
                        Button("Report comment") { report("comment/" + clip.id + "/" + comment.id, comment.author, "Comment on " + clip.title) }
                    }
                }
            }
            Section("Your comment") {
                TextField("Write a comment", text: $bodyText, axis: .vertical)
                    .lineLimit(2...5)
                    .accessibilityIdentifier("discussion.draft")
                    .onChange(of: bodyText) { _, _ in requestID = UUID() }
                Button("Send comment") {
                    run {
                        try await service.comment(id: requestID, clip: clip.id, body: bodyText)
                        bodyText = ""; requestID = UUID()
                    }
                }
                .buttonStyle(StudioAction())
                .accessibilityIdentifier("discussion.send")
                .disabled(bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || bodyText.unicodeScalars.count > 500)
                Text("\(bodyText.unicodeScalars.count) / 500")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(bodyText.unicodeScalars.count > 500 ? NexusTheme.danger : NexusTheme.secondary)
                if bodyText.unicodeScalars.count > 500 {
                    Text("Shorten your comment to 500 characters.").font(.footnote).foregroundStyle(NexusTheme.danger)
                }
            }
            if let errorText { Text(errorText).foregroundStyle(NexusTheme.danger) }
            if busy { ProgressView() }
            Button("Refresh comments") { run {} }
        }
        .nexusReadingColumn()
        .scrollDismissesKeyboard(.interactively)
        .disabled(busy).navigationTitle("Comments").task { run {} }
        .alert("Delete your comment?", isPresented: Binding(get: { deleting != nil },
            set: { if !$0 { deleting = nil } }), presenting: deleting) { comment in
            Button("Delete", role: .destructive) {
                run { try await service.remove(comment: comment.id, clip: clip.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { comment in Text(comment.body) }
    }

    private func run(_ change: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; errorText = nil
        Task {
            defer { busy = false }
            do {
                guard let viewer = service.account.identity?.userID else { throw IdentityIssue.signInAgain }
                try await change()
                let fresh = try await service.comments(clip.id)
                guard viewer == service.account.identity?.userID else { throw IdentityIssue.signInAgain }
                comments = fresh
            } catch {
                // Never leave a revoked discussion or a stale deletion action visible.
                comments = []
                deleting = nil
                errorText = error.localizedDescription
            }
        }
    }
}

@MainActor
private struct HighlightShareForm: View {
    let model: FirebaseWorkspaceModel
    let clip: GamingHighlight
    let openMessages: (String) -> Void
    @State private var recipients: [FirebaseCommunityHighlights.Recipient] = []
    @State private var peer = ""
    @State private var requestID = UUID()
    @State private var busy = false
    @State private var notice: String?
    @State private var sentTo: String?
    private var service: FirebaseCommunityHighlights { .init(account: model.account) }
    private var target: String { peer.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Form {
            Section(clip.title) {
                if let sentTo {
                    Label("Highlight sent", systemImage: "checkmark.circle.fill").foregroundStyle(NexusTheme.accent)
                    Button("Open conversation") { openMessages(sentTo) }
                } else {
                    ForEach(recipients) { person in
                        Button { peer = person.id } label: {
                            HStack {
                                Text(person.label)
                                Spacer()
                                if target == person.id { Image(systemName: "checkmark.circle.fill") }
                            }.frame(minHeight: 44)
                        }
                    }
                    TextField("Player account ID", text: $peer).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onChange(of: peer) { _, _ in requestID = UUID(); notice = nil }
                    if let notice { Text(notice).foregroundStyle(NexusTheme.danger) }
                    if busy { ProgressView("Sending highlight") }
                    Button("Send highlight", action: send).buttonStyle(StudioAction())
                        .disabled(!FirebaseIdentityService.validUID(target) || target == model.account.identity?.userID)
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(busy).navigationTitle("Share to Inbox")
        .task {
            let author = UUID(uuidString: clip.id) == nil ? nil : clip.creator
            do { recipients = try await service.recipients(creator: author) }
            catch { if !Task.isCancelled { notice = "Couldn’t load recent chats. Enter a player ID to continue." } }
        }
    }

    private func send() {
        guard !busy, sentTo == nil else { return }
        let recipient = target
        busy = true; notice = nil
        Task {
            defer { busy = false }
            do {
                try await service.share(clip, to: recipient, requestID: requestID)
                sentTo = recipient
            } catch CaseServiceIssue.denied { notice = "This player can’t receive the highlight. Check the account and message permissions." }
            catch { notice = error.localizedDescription }
        }
    }
}

@MainActor
struct SharedHighlightView: View {
    let model: FirebaseWorkspaceModel
    let id: String
    @State private var entry: GamingHighlight?
    @State private var errorText: String?
    @Environment(\.nexusDefaultClipMute) private var defaultMute
    @State private var muted = true
    @State private var playing = false
    @State private var retry = 0
    @Environment(\.scenePhase) private var phase
    private struct PlaybackRequest: Equatable {
        let clip: String
        let active: Bool
        let attempt: Int
    }

    var body: some View {
        Form {
            if let entry {
                Section(entry.game) {
                    Text(entry.title).font(.headline)
                    if UUID(uuidString: id) != nil {
                        if playing {
                            UploadedClipPlayer(account: model.account, id: id, active: phase == .active, muted: $muted)
                        } else { Button("Play highlight") { playing = true } }
                    } else {
                        TacticalClipView(assetID: id, title: entry.title, active: phase == .active, selected: playing,
                                         muted: $muted, activate: { playing = true }, bundledPlaybackOnly: model.account.configuration.isEmulator)
                    }
                }
            } else if let errorText {
                NexusFeedback(message: errorText, problem: true)
                Button("Retry") { retry += 1 }
            } else { ProgressView("Loading highlight") }
        }
        .nexusReadingColumn()
        .onChange(of: phase) { _, next in
            if next != .active { playing = false; entry = nil }
        }
        .onDisappear { playing = false; entry = nil }
        .navigationTitle("Shared highlight")
        // A retry must reestablish the same access checks as the first open.
        .task(id: PlaybackRequest(clip: id, active: phase == .active, attempt: retry)) {
            playing = false
            entry = nil
            guard phase == .active else { return }
            await load()
            guard UUID(uuidString: id) != nil else { return }
            while !Task.isCancelled && entry != nil {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                await load()
            }
        }
        .onChange(of: defaultMute, initial: true) { _, value in muted = value }
    }
    private func load() async {
        errorText = nil
        if let bundled = LocalHighlightRepository.catalog.first(where: { $0.id == id }) { entry = bundled; return }
        do {
            guard let uid = model.account.identity?.userID else { throw IdentityIssue.signInAgain }
            let clip = try await FirebaseCommunityHighlights(account: model.account).clip(id)
            try Task.checkCancellation()
            guard clip.status == "approved", clip.id == id,
                  uid == model.account.identity?.userID, phase == .active else { throw CaseServiceIssue.missing }
            entry = clip.entry
        } catch is CancellationError { }
        catch {
            guard !Task.isCancelled else { return }
            entry = nil
            playing = false
            errorText = "This highlight is unavailable to your account."
        }
    }
}

@MainActor
private struct HighlightLoungeLink: View {
    let service: FirebaseCommunityHighlights
    let clip: CommunityHighlight
    let open: (String) -> Void
    @State private var notice: String?
    @Environment(\.scenePhase) private var phase
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                guard !checking else { return }
                checking = true
            } label: {
                Label(checking ? "Checking lounge" : "View creator’s lounge", systemImage: "headphones")
                    .frame(minHeight: 44)
            }
            .disabled(checking || phase != .active)
            .accessibilityHint("Checks membership and opens room details. Voice stays off.")
            if let notice {
                Text(notice).font(.footnote).foregroundStyle(NexusTheme.secondary)
            }
        }
        .task(id: checking && phase == .active) {
            guard checking, phase == .active else { return }
            notice = nil
            defer { if !Task.isCancelled { checking = false } }
            do {
                // Persistent room membership alone does not prove live audio.
                let current = try await service.liveLounge(for: clip)
                try Task.checkCancellation()
                if let current { open(current) }
                else { notice = "This lounge isn’t available to you right now." }
            } catch is CancellationError { }
            catch { if !Task.isCancelled { notice = "Couldn't check this lounge. Tap to retry." } }
        }
        .onChange(of: phase) { _, next in if next != .active { checking = false } }
        .onDisappear { checking = false }
    }
}

@MainActor
private struct HighlightCreatorCard: View {
    let model: FirebaseWorkspaceModel
    let owner: String
    let message: (String) -> Void
    @State private var card: GamerCard?
    @State private var notice: String?
    @State private var retry = 0
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Form {
            if let card {
                GamerCardSummary(card: card)
                if owner != model.account.identity?.userID {
                    Button("Message player") { dismiss(); message(owner) }
                    InvitePlayerButton(model: model, peer: owner).id(owner)
                }
            } else if let notice {
                Text(notice)
                Button("Reload profile") { retry += 1 }
            } else { ProgressView("Checking profile access") }
        }
        .nexusReadingColumn()
        .navigationTitle("Creator profile")
        .task(id: phase == .active ? retry : -1) {
            card = nil
            notice = nil
            guard phase == .active, let uid = model.account.identity?.userID else { return }
            do {
                let shared = try await FirebaseGamerCards(account: model.account).read(owner)?.card
                guard !Task.isCancelled, uid == model.account.identity?.userID else { return }
                card = shared
                notice = shared == nil ? "This player has no shared profile available." : nil
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
            }
        }
        .onDisappear { card = nil }
    }
}
