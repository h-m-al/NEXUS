import SwiftUI

@MainActor
struct FirebaseHighlightsForm: View {
    let model: FirebaseWorkspaceModel
    let openRoom: (String) -> Void
    let openMessages: (String) -> Void
    let report: (String, String?, String) -> Void
    @Environment(\.scenePhase) private var scenePhase
    private struct Destination: Identifiable {
        let clip: GamingHighlight
        let sharing: Bool
        var id: String { (sharing ? "share-" : "comments-") + clip.id }
    }
    @State private var destination: Destination?
    @State private var savedOnly = false
    @State private var loaded = false
    @State private var loading = false
    @State private var loadIssue: String?
    @State private var submitted = false
    @State private var refreshToken = UUID()
    @State private var pendingReaction: String?
    @State private var reactionError: String?
    @State private var feedback = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
            NavigationLink { CommunityClipComposer(service: service, completed: afterUpload) } label: {
                Label("Upload clip", systemImage: "square.and.arrow.up").font(.headline)
            }
            Button("Refresh highlights", systemImage: "arrow.clockwise", action: reload)
                .disabled(loading || pendingReaction != nil)
            Picker("Show highlights", selection: $savedOnly) {
                Text("For you").tag(false)
                Text("Bookmarks").tag(true)
            }.pickerStyle(.segmented)
            if loading { ProgressView("Loading highlights") }
            if let loadIssue {
                Label(loadIssue, systemImage: "exclamationmark.circle").foregroundStyle(NexusTheme.danger)
                Button("Try again", action: reload)
            }
            if submitted {
                Label("Submitted for review. Check My uploads for the decision.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(NexusTheme.accent)
            }
        }
        .sheet(item: $destination) { item in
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
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            if !loaded { reload() }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                guard loaded, !loading, destination == nil, pendingReaction == nil, playingID == nil else { continue }
                let token = refreshToken
                do {
                    let next = try await service.approved()
                    let mine = try await service.mine()
                    guard !Task.isCancelled, token == refreshToken, playingID == nil else { continue }
                    if next != published { published = next }
                    if mine != uploads { uploads = mine }
                    if !mine.contains(where: { $0.status == "pending" }) { submitted = false }
                    loadIssue = nil
                } catch {
                    if !Task.isCancelled && token == refreshToken { loadIssue = "Couldn’t refresh clips. Check your connection." }
                }
            }
        }
        .onChange(of: defaultMute, initial: true) { _, value in muted = value }
        .sensoryFeedback(.success, trigger: feedback)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && loaded { reload() }
        }
        if !uploads.isEmpty {
            DisclosureGroup("My uploads") {
                ForEach(uploads) { clip in
                    if clip.status == "draft" {
                        NavigationLink("Resume upload · " + clip.title) {
                            CommunityClipComposer(service: service, draft: clip, completed: afterUpload)
                        }
                    } else { LabeledContent(clip.title, value: clip.status.capitalized) }
                }
            }
        }
        let entries = published.map(\.entry) + LocalHighlightRepository.catalog
        let clips = RankedHighlight.feed(entries, interactions: reactions, preferences: preferences.matching, savedOnly: savedOnly)
        if loaded && clips.isEmpty { Section { Text("Bookmark a highlight to see it here.") } }
        ForEach(clips) { ranked in
            let clip = ranked.entry
            let original = published.first { $0.id == clip.id }
            Section {
                if original != nil {
                    if playingID == clip.id {
                        UploadedClipPlayer(account: model.account, id: clip.id, active: scenePhase == .active, muted: $muted)
                            .onScrollVisibilityChange(threshold: 0.45) { if !$0 && playingID == clip.id { playingID = nil } }
                        Toggle("Mute playback", isOn: $muted)
                    } else {
                        Button { playingID = clip.id } label: {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(clip.game).font(.title.bold()).foregroundStyle(NexusTheme.text)
                                Text(clip.title).font(.headline).foregroundStyle(NexusTheme.text)
                                Label("Play highlight", systemImage: "play.circle.fill").font(.headline)
                            }
                            .padding(20).frame(maxWidth: .infinity, minHeight: 156, alignment: .leading)
                            .background(NexusTheme.raised, in: RoundedRectangle(cornerRadius: 20))
                        }.buttonStyle(.borderless)
                    }
                } else {
                    TacticalClipView(assetID: clip.id, title: clip.title, active: scenePhase == .active,
                                     selected: playingID == clip.id, muted: $muted, activate: { playingID = clip.id },
                                     bundledPlaybackOnly: model.account.configuration.isEmulator)
                }
                if original == nil || playingID == clip.id { Text(clip.title).font(.headline) }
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
                if pendingReaction == clip.id { ProgressView("Saving") }
                if let reactionError, reactionError == clip.id {
                    Text("Couldn’t save this change. Refresh highlights and try again.").foregroundStyle(NexusTheme.danger)
                }
                if original == nil || original?.owner != model.account.identity?.userID {
                    Button("Report highlight", systemImage: "flag") { report(clip.id, original?.owner, clip.title) }
                }
            } header: { Text(original == nil ? clip.game + " · " + clip.creator : "Community clip") }
        }
    }

    @ViewBuilder private func actions(_ clip: GamingHighlight, comments: Bool) -> some View {
        reactionButton(.like, clip)
        if comments {
            Button("Comments", systemImage: "bubble.left") {
                playingID = nil
                destination = Destination(clip: clip, sharing: false)
            }
        }
        Button("Share", systemImage: "square.and.arrow.up") {
            playingID = nil
            destination = Destination(clip: clip, sharing: true)
        }
    }

    private func reactionButton(_ action: HighlightAction, _ clip: GamingHighlight) -> some View {
        let like = action == .like
        let selected = (like ? reactions.liked : reactions.saved).contains(clip.id)
        let title = like ? (selected ? "Unlike" : "Like") : (selected ? "Remove bookmark" : "Bookmark")
        let symbol = like ? "heart" : "bookmark"
        return Button {
            guard pendingReaction == nil, !loading else { return }
            pendingReaction = clip.id
            reactionError = nil
            Task {
                defer { pendingReaction = nil }
                do {
                    let service = FirebaseHighlightReactions(account: model.account)
                    try await service.set(action, to: !selected, clipID: clip.id)
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                        reactions.set(action, to: !selected, clipID: clip.id)
                    }
                    if !like { feedback += 1 }
                } catch { reactionError = clip.id }
            }
        } label: {
            Label(title, systemImage: symbol + (selected ? ".fill" : ""))
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .foregroundStyle(selected ? NexusTheme.accent : NexusTheme.text)
        }
        .disabled(loading || pendingReaction != nil || !loaded)
        .accessibilityLabel(title + " " + clip.title)
        .accessibilityValue(selected ? "Selected" : "Off")
    }

    private func afterUpload() {
        submitted = true
        reload()
    }

    private func reload() {
        guard !loading, pendingReaction == nil else { return }
        refreshToken = UUID()
        loading = true; loadIssue = nil
        Task {
            defer { loading = false }
            do {
                preferences = try await FirebasePrivatePreferences(account: model.account).load().squad
                reactions = try await FirebaseHighlightReactions(account: model.account).load()
                published = try await service.approved()
                uploads = try await service.mine()
                loaded = true
                if !uploads.contains(where: { $0.status == "pending" }) { submitted = false }
            } catch { loadIssue = error.localizedDescription }
        }
    }
}

@MainActor
private struct CommunityDiscussion: View {
    let service: FirebaseCommunityHighlights
    let clip: GamingHighlight
    let report: (String, String?, String) -> Void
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
                        Button("Report comment") { report("comment/" + clip.id + "/" + comment.id, comment.author, "Comment on " + clip.title) }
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
        }.scrollDismissesKeyboard(.interactively).disabled(busy).navigationTitle("Comments").task { run {} }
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
                    Button("Send highlight", action: send).buttonStyle(.borderedProminent)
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
