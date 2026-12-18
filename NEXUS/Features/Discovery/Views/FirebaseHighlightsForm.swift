import SwiftUI

@MainActor
struct FirebaseHighlightsForm: View {
    let model: FirebaseWorkspaceModel
    let openRoom: (String) -> Void
    let openMessages: (String) -> Void
    let report: (String, String?) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var savedOnly = false
    @Environment(\.nexusDefaultClipMute) private var defaultMute
    @State private var muted = true
    @State private var playingID: String?
    @State private var preferences = SquadPreferences()
    @State private var reactions = HighlightInteractions()
    @State private var published: [CommunityHighlight] = []
    @State private var uploads: [CommunityHighlight] = []
    private var service: FirebaseCommunityHighlights { .init(account: model.account) }

    var body: some View {
        Section {
            HStack {
                NavigationLink { CommunityClipComposer(service: service, completed: reload) } label: {
                    Label("Upload clip", systemImage: "square.and.arrow.up").font(.headline)
                }
                Spacer()
                Button("Refresh highlights", systemImage: "arrow.clockwise", action: reload).labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
            }.buttonStyle(.borderless)
            Picker("Show highlights", selection: $savedOnly) {
                Text("For you").tag(false)
                Text("Bookmarks").tag(true)
            }.pickerStyle(.segmented)
        }.task { reload() }.onChange(of: defaultMute, initial: true) { _, value in muted = value }
        if !uploads.isEmpty {
            DisclosureGroup("My uploads") {
                ForEach(uploads) { clip in
                    if clip.status == "draft" {
                        NavigationLink("Resume upload · " + clip.title) {
                            CommunityClipComposer(service: service, draft: clip, completed: reload)
                        }
                    } else { LabeledContent(clip.title, value: clip.status.capitalized) }
                }
            }
        }
        let entries = published.map(\.entry) + LocalHighlightRepository.catalog
        let clips = RankedHighlight.feed(entries, interactions: reactions, preferences: preferences.matching, savedOnly: savedOnly)
        if clips.isEmpty { Section { Text("Bookmark a highlight to see it here.") } }
        ForEach(clips) { ranked in
            let clip = ranked.entry
            let original = published.first { $0.id == clip.id }
            Section {
                if original != nil {
                    if playingID == clip.id {
                        UploadedClipPlayer(account: model.account, id: clip.id, active: scenePhase == .active, muted: $muted)
                            .onScrollVisibilityChange(threshold: 0.45) { if !$0 && playingID == clip.id { playingID = nil } }
                        Toggle("Mute playback", isOn: $muted)
                    } else { Button("Play highlight", systemImage: "play.circle.fill") { playingID = clip.id } }
                } else {
                    TacticalClipView(assetID: clip.id, title: clip.title, active: scenePhase == .active,
                                     selected: playingID == clip.id, muted: $muted, activate: { playingID = clip.id },
                                     bundledPlaybackOnly: model.account.configuration.isEmulator)
                }
                Text(clip.title).font(.headline)
                if let original {
                    NavigationLink("Creator profile") { HighlightCreatorCard(model: model, owner: original.owner, message: openMessages) }
                }
                if let original, original.lounge != nil {
                    LiveHighlightLounge(service: service, clip: original, open: openRoom)
                }
                if !clip.summary.isEmpty { Text(clip.summary).foregroundStyle(.secondary) }
                if !ranked.match.reasons.isEmpty { Text(ranked.match.reasons.joined(separator: " · ")).font(.caption) }
                ViewThatFits(in: .horizontal) {
                    HStack { actions(clip, comments: original?.allowComments != false) }
                    VStack(alignment: .leading) { actions(clip, comments: original?.allowComments != false) }
                }.buttonStyle(.borderless).labelStyle(HighlightActionLabel())
                reactionButton(.save, clip)
                if original == nil || original?.owner != model.account.identity?.userID {
                    Button("Report highlight", systemImage: "flag") { report(clip.id, original?.owner) }
                }
            } header: { Text(clip.game + " · " + clip.creator) }
        }
    }

    @ViewBuilder private func actions(_ clip: GamingHighlight, comments: Bool) -> some View {
        reactionButton(.like, clip)
        if comments {
            NavigationLink { CommunityDiscussion(service: service, clip: clip, report: report) } label: {
                Label("Comments", systemImage: "bubble.left")
            }
        }
        NavigationLink { HighlightShareForm(model: model, clip: clip) } label: { Label("Share", systemImage: "square.and.arrow.up") }
    }

    private func reactionButton(_ action: HighlightAction, _ clip: GamingHighlight) -> some View {
        let like = action == .like
        let selected = (like ? reactions.liked : reactions.saved).contains(clip.id)
        let title = like ? (selected ? "Unlike" : "Like") : (selected ? "Remove bookmark" : "Bookmark")
        let symbol = like ? "heart" : "bookmark"
        return Button(title, systemImage: symbol + (selected ? ".fill" : "")) {
            model.perform {
                let service = FirebaseHighlightReactions(account: model.account)
                try await service.set(action, to: !selected, clipID: clip.id)
                reactions = try await service.load()
                return nil
            }
        }.accessibilityLabel(title + " " + clip.title)
    }

    private func reload() {
        model.perform {
            let settings = try await FirebasePrivatePreferences(account: model.account).load()
            let interactions = try await FirebaseHighlightReactions(account: model.account).load()
            let clips = try await service.approved()
            let mine = try await service.mine()
            preferences = settings.squad; reactions = interactions; published = clips; uploads = mine
            return nil
        }
    }
}

@MainActor
private struct CommunityDiscussion: View {
    let service: FirebaseCommunityHighlights
    let clip: GamingHighlight
    let report: (String, String?) -> Void
    @State private var comments: [CommunityComment] = []
    @State private var bodyText = ""
    @State private var requestID = UUID()
    @State private var errorText: String?
    @State private var busy = false

    var body: some View {
        Form {
            Section(clip.title) {
                if !busy && comments.isEmpty && errorText == nil { Text("Start the discussion.") }
                ForEach(comments) { comment in
                    VStack(alignment: .leading) {
                        Text(comment.author == service.account.identity?.userID ? "You" : comment.author).font(.caption)
                        Text(comment.body)
                    }
                    if comment.author == service.account.identity?.userID {
                        Button("Delete my comment", role: .destructive) {
                            run { try await service.remove(comment: comment.id, clip: clip.id) }
                        }
                    } else {
                        Button("Report comment") { report("comment/" + clip.id + "/" + comment.id, comment.author) }
                    }
                }
            }
            Section("Your comment") {
                TextField("Write a comment", text: $bodyText, axis: .vertical)
                    .onChange(of: bodyText) { _, _ in requestID = UUID() }
                Button("Send comment") {
                    run {
                        try await service.comment(id: requestID, clip: clip.id, body: bodyText)
                        bodyText = ""; requestID = UUID()
                    }
                }.disabled(bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || bodyText.count > 500)
            }
            if let errorText { Text(errorText).foregroundStyle(NexusTheme.danger) }
            if busy { ProgressView() }
            Button("Refresh comments") { run {} }
        }.disabled(busy).navigationTitle("Comments").task { run {} }
    }

    private func run(_ change: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; errorText = nil
        Task {
            defer { busy = false }
            do { try await change(); comments = try await service.comments(clip.id) }
            catch { errorText = error.localizedDescription }
        }
    }
}

@MainActor
private struct HighlightShareForm: View {
    let model: FirebaseWorkspaceModel
    let clip: GamingHighlight
    @State private var peer = ""
    @State private var requestID = UUID()
    @State private var busy = false
    @State private var notice: String?
    @State private var sent = false

    var body: some View {
        Form {
            Section(clip.title) {
                TextField("Player account ID", text: $peer).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: peer) { _, _ in requestID = UUID(); sent = false; notice = nil }
                Button("Send highlight") {
                    guard let uid = model.account.identity?.userID, !busy else { return }
                    busy = true
                    let messages = FirebaseDirectMessages(account: model.account, viewer: uid)
                    Task {
                        defer { busy = false }
                        do {
                            try await messages.openInbox()
                            try await messages.send(id: requestID, to: peer.trimmingCharacters(in: .whitespacesAndNewlines),
                                                    body: SharedHighlight.message(id: clip.id, title: clip.title))
                            sent = true; notice = "Highlight sent."
                        } catch { notice = error.localizedDescription }
                    }
                }.disabled(sent || !FirebaseIdentityService.validUID(peer.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            if let notice { Text(notice) }
        }.disabled(busy).navigationTitle("Share highlight")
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
    @Environment(\.scenePhase) private var phase
    var body: some View {
        Form {
            if let entry {
                Section(entry.game) {
                    Text(entry.title).font(.headline)
                    if UUID(uuidString: id) != nil {
                        if playing {
                            UploadedClipPlayer(account: model.account, id: id, active: phase == .active, muted: $muted)
                            Toggle("Mute playback", isOn: $muted)
                        } else { Button("Play highlight") { playing = true } }
                    } else {
                        TacticalClipView(assetID: id, title: entry.title, active: phase == .active, selected: playing,
                                         muted: $muted, activate: { playing = true }, bundledPlaybackOnly: model.account.configuration.isEmulator)
                    }
                }
            } else if let errorText { Text(errorText); Button("Retry") { Task { await load() } } }
            else { ProgressView("Loading highlight") }
        }.navigationTitle("Shared highlight").task { await load() }
            .onChange(of: defaultMute, initial: true) { _, value in muted = value }
    }
    private func load() async {
        errorText = nil
        if let bundled = LocalHighlightRepository.catalog.first(where: { $0.id == id }) { entry = bundled; return }
        do {
            let clip = try await FirebaseCommunityHighlights(account: model.account).clip(id)
            guard clip.status == "approved" else { throw CaseServiceIssue.missing }
            entry = clip.entry
        } catch { errorText = "This highlight is unavailable to your account." }
    }
}

@MainActor
private struct LiveHighlightLounge: View {
    let service: FirebaseCommunityHighlights
    let clip: CommunityHighlight
    let open: (String) -> Void
    @State private var room: String?
    @State private var notice: String?
    @Environment(\.scenePhase) private var phase
    var body: some View {
        VStack(alignment: .leading) {
            if room != nil {
                Button("LIVE · Join creator’s lounge", systemImage: "waveform") {
                    Task {
                        do {
                            if let current = try await service.liveLounge(for: clip) { open(current) }
                            else { room = nil; notice = "This lounge is no longer available." }
                        } catch { notice = error.localizedDescription }
                    }
                }
            }
            if let notice { Text(notice).font(.caption) }
        }.task(id: phase == .active) {
            guard phase == .active else { room = nil; return }
            while !Task.isCancelled {
                room = try? await service.liveLounge(for: clip)
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
    }
}

@MainActor
private struct HighlightCreatorCard: View {
    let model: FirebaseWorkspaceModel
    let owner: String
    let message: (String) -> Void
    @State private var card: GamerCard?
    @State private var notice: String?
    var body: some View {
        Form {
            if let card {
                GamerCardSummary(card: card)
                if owner != model.account.identity?.userID {
                    Button("Message player") { message(owner) }
                }
            } else if let notice {
                Text(notice)
                Button("Reload profile") { Task { await load() } }
            } else { ProgressView() }
        }.navigationTitle("Creator profile").task { await load() }
    }
    private func load() async {
        do {
            card = try await FirebaseGamerCards(account: model.account).read(owner)?.card
            notice = card == nil ? "This player has no shared profile available." : nil
        } catch { card = nil; notice = error.localizedDescription }
    }
}

private struct HighlightActionLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 4) {
            configuration.icon.font(.title3.weight(.semibold)).frame(width: 48, height: 48)
                .background(NexusTheme.raised, in: Circle())
            configuration.title.font(.caption)
        }.foregroundStyle(NexusTheme.text).frame(maxWidth: .infinity).fixedSize(horizontal: false, vertical: true)
    }
}
