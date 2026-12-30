import Foundation
import SwiftUI
import Combine
import AVFoundation
import AVKit
import PhotosUI
import CoreTransferable
import UniformTypeIdentifiers

@MainActor
struct UploadedClipPlayer: View {
    let account: FirebaseIdentityService
    let id: String
    let active: Bool
    @Binding var muted: Bool
    var preview: Data? = nil
    var positions: ReelPositions? = nil
    @State private var lease: UUID?
    var readiness: (Bool) -> Void = { _ in }
    @State private var player: AVPlayer?
    @State private var file: TemporaryPlaybackFile?
    @State private var generation = UUID()
    @State private var errorText: String?
    @State private var attempt = 0
    @State private var needsResume = false
    @State private var advancing = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if StudioMediaFocus.shared.voiceActive {
                Label("Playback paused for voice", systemImage: "headphones").frame(minHeight: 64)
            } else if needsResume {
                Button("Resume playback", systemImage: "play.fill") {
                    needsResume = false
                    attempt += 1
                }.disabled(!active || phase != .active)
            } else if let errorText {
                VStack(alignment: .leading, spacing: 10) {
                    NexusFeedback(message: errorText, problem: true)
                    Button("Retry playback") { attempt += 1 }.buttonStyle(.bordered)
                }.padding().nexusSurface()
            } else if let player, let item = player.currentItem {
                StudioVideo(player: player, item: item, clipID: id,
                            initialTime: positions?.resume(id) ?? 0, advancing: advancing,
                            playingID: "media.playing." + id,
                            videoLabel: preview == nil ? "Highlight video" : "Selected video preview",
                            muted: $muted) {
                    guard self.player === player else { return }
                    stop()
                    errorText = "Playback stalled. Check your connection and retry."
                }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .observePlayback(player, item: item) { playing in
                        guard self.player === player, self.player?.currentItem === item else { return }
                        advancing = playing
                        if playing { readiness(true) }
                    }
                    .onReceive(item.publisher(for: \.status).receive(on: RunLoop.main)) { status in
                        guard self.player?.currentItem === item else { return }
                        if status == .failed { stop(); errorText = "This MP4 could not be played." }
                    }
            } else if active {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(NexusTheme.raised)
                    .aspectRatio(1.6, contentMode: .fit)
                    .overlay { ProgressView("Loading clip").padding() }
            }
        }
        .onChange(of: active && phase == .active) { _, available in
            if !available { needsResume = true; stop() }
        }
        .task(id: active && phase == .active && !needsResume ? attempt : -1) {
            stop()
            guard !needsResume, active, phase == .active else { return }
            guard let key = UUID(uuidString: id) else {
                errorText = "This clip identifier is unavailable."
                return
            }
            let focus = StudioMediaFocus.shared
            guard let ticket = focus.reserve() else { needsResume = true; return }
            lease = ticket
            let operation = generation
            defer {
                if player == nil, generation == operation, lease == ticket {
                    focus.release(ticket)
                    lease = nil
                }
            }
            do {
                guard let uid = account.identity?.userID else { throw IdentityIssue.signInAgain }
                let data: Data
                if let preview { data = preview }
                else { data = try await account.highlightMedia(id: key) }
                try Task.checkCancellation()
                guard generation == operation, focus.owner == ticket else { return }
                try FirebaseCommunityHighlights.checkMP4(data)
                let source = try await TemporaryPlaybackFile.prepare(data)
                try Task.checkCancellation()
                guard !needsResume, generation == operation, uid == account.identity?.userID,
                      phase == .active, active else { return }
                let next = AVPlayer(url: source.url)
                next.isMuted = true
                guard focus.attach(next, ticket: ticket, id: id, positions: positions) else {
                    needsResume = true
                    return
                }
                file = source
                player = next
            } catch is CancellationError { }
            catch {
                if !Task.isCancelled, generation == operation, focus.owner == ticket {
                    errorText = (error as? CaseServiceIssue)?.localizedDescription ?? "Couldn’t prepare the clip. Try again."
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)
            .receive(on: RunLoop.main)) { notification in
            if let item = notification.object as? AVPlayerItem, item === player?.currentItem {
                stop(); errorText = "This MP4 could not be played."
            }
        }
        .onChange(of: StudioMediaFocus.shared.owner) { _, owner in
            if let lease, lease != owner { needsResume = true; stop() }
        }
        .onChange(of: StudioMediaFocus.shared.voiceActive, initial: true) { _, voice in
            if voice { needsResume = true; stop() }
        }
        .onDisappear { needsResume = true; stop() }
    }

    private func stop() {
        advancing = false
        readiness(false)
        StudioMediaFocus.shared.release(lease)
        lease = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        generation = UUID()
        file = nil
        errorText = nil
    }
}

// The picker owns the source URL only for this transfer. Export MOV originals while it is available.
nonisolated private struct LibraryHighlight: Transferable {
    let bytes: Data

    private enum Issue: LocalizedError {
        case length, conversion, size
        var errorDescription: String? {
            switch self {
            case .length: "Choose a clip up to three minutes long."
            case .conversion: "This video could not be converted to MP4. Choose another clip."
            case .size: "Choose a shorter clip. The MP4 must fit within 8 MiB."
            }
        }
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            try await prepare(received.file)
        }
    }

    static func prepare(_ source: URL) async throws -> LibraryHighlight {
        guard source.isFileURL else { throw Issue.conversion }
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0, duration <= 180 else { throw Issue.length }
        guard try await asset.load(.isPlayable),
              !(try await asset.loadTracks(withMediaType: .video)).isEmpty else { throw Issue.conversion }
        try Task.checkCancellation()
        // Export both Photos and Files selections without copying the source's
        // top-level metadata (for example a recording location or author).
        let output = try ClipScratch.exportURL()
        defer { try? FileManager.default.removeItem(at: output) }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetMediumQuality),
              session.supportedFileTypes.contains(.mp4) else { throw Issue.conversion }
        session.metadata = []
        session.fileLengthLimit = 8 * 1024 * 1024
        try await session.export(to: output, as: .mp4)
        try Task.checkCancellation()
        let size = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let exportedDuration = try await AVURLAsset(url: output).load(.duration).seconds
        guard (12...(8 * 1024 * 1024)).contains(size), abs(exportedDuration - duration) < 0.25 else { throw Issue.size }
        return LibraryHighlight(bytes: try Data(contentsOf: output))
    }

    static func fromFiles(_ url: URL) async throws -> LibraryHighlight {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        return try await prepare(url)
    }

    static func explain(_ error: Error) -> String {
        (error as? Issue)?.localizedDescription ?? "Can’t prepare this video. Choose a playable clip up to 3 minutes and try again."
    }
}

@MainActor
struct CommunityClipComposer: View {
    let service: FirebaseCommunityHighlights
    let completed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var id: UUID
    @State private var title: String
    @State private var game: String
    @State private var comments: Bool
    @State private var showLive: Bool
    @State private var room: String
    @State private var picking = false
    @State private var libraryItem: PhotosPickerItem?
    @FocusState private var editingCaption: Bool
    @State private var readingLibrary = false
    @State private var document: URL?
    @State private var restoring = false
    @State private var previewing = false
    @State private var muted = true
    @State private var videoRevision = UUID()
    @State private var bytes: Data?
    @State private var name = ""
    @State private var busy = false
    @State private var errorText: String?
    @State private var submitted = false
    @State private var storingDraft = false
    @State private var draftSaved = false
    @State private var loadingSample = false
    @State private var sampleTask: Task<Void, Never>?
    let resuming: Bool
    private var ready: Bool {
        !readingLibrary && !loadingSample && !busy && !restoring && document == nil && bytes != nil &&
        (1...80).contains(title.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count) &&
        (!showLive || !room.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    init(service: FirebaseCommunityHighlights, draft: CommunityHighlight? = nil, completed: @escaping () -> Void) {
        self.service = service; self.completed = completed; resuming = draft != nil
        _id = State(initialValue: draft.flatMap { UUID(uuidString: $0.id) } ?? UUID())
        _title = State(initialValue: draft?.title ?? "")
        _game = State(initialValue: draft?.game ?? FirebaseCommunityHighlights.games[0])
        _comments = State(initialValue: draft?.allowComments ?? true)
        _showLive = State(initialValue: draft?.lounge != nil)
        _room = State(initialValue: draft?.lounge ?? "")
    }

    var body: some View {
        Form {
            Section {
                StudioHeading(symbol: "film.stack", eyebrow: resuming || draftSaved ? "Private draft" : "Share a moment",
                    title: bytes == nil ? "Pick your clip" : "Review your clip",
                    detail: "Choose up to 3 minutes. The prepared MP4 must fit within 8 MiB.")
            }.listRowBackground(NexusTheme.surface)
            Section("Video") {
                if previewing, let bytes {
                    UploadedClipPlayer(account: service.account, id: id.uuidString, active: !busy, muted: $muted, preview: bytes)
                        .id(videoRevision)
                }
                PhotosPicker("Choose from Photos", selection: $libraryItem, matching: .videos)
                    .accessibilityIdentifier("upload.photos")
                    .disabled(readingLibrary || document != nil || draftSaved)
                Button("Choose MP4 from Files") { picking = true }.disabled(readingLibrary || document != nil || draftSaved)
                if service.account.configuration.isEmulator {
                    Menu("Choose a sample clip") {
                        ForEach(LocalHighlightRepository.catalog) { clip in
                            Button(clip.title) { chooseSample(clip) }
                        }
                    }.disabled(readingLibrary || document != nil || draftSaved)
                    .accessibilityIdentifier("upload.sample")
                }
                if readingLibrary || document != nil || loadingSample { ProgressView("Preparing video") }
                if restoring { ProgressView("Checking your saved draft") }
                if let bytes {
                    Label(name, systemImage: "film").font(.subheadline.bold())
                    Text(ByteCountFormatter.string(fromByteCount: Int64(bytes.count), countStyle: .file))
                        .font(.caption.monospacedDigit()).foregroundStyle(NexusTheme.secondary)
                    Button(previewing ? "Stop preview" : "Preview selected video") { previewing.toggle() }
                }
            }
            .disabled(loadingSample)
            Section("Details") {
                TextField("Caption", text: $title, axis: .vertical).lineLimit(2...4).disabled(resuming || submitted)
                    .focused($editingCaption)
                    .accessibilityIdentifier("upload.caption")
                Text("\(title.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count) / 80")
                    .font(.caption.monospacedDigit()).foregroundStyle(NexusTheme.secondary)
                Picker("Game", selection: $game) {
                    ForEach(FirebaseCommunityHighlights.games, id: \.self) { Text($0) }
                }.disabled(resuming || submitted)
                Toggle("Allow comments", isOn: $comments).disabled(resuming || submitted)
                Toggle("Link a public lounge", isOn: $showLive).disabled(resuming || submitted)
                if showLive {
                    Text("Viewers can check the public lounge while you’re there. Linking it won’t turn on your microphone.").font(.footnote).foregroundStyle(NexusTheme.secondary)
                    TextField("Public lounge you joined", text: $room).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .disabled(resuming || submitted)
                }
            }
            if draftSaved {
                Label("Saved to My uploads. Only you can play this draft until you submit it for review.", systemImage: "checkmark.circle.fill")
                    .accessibilityIdentifier("upload.saved")
            } else if resuming || submitted {
                Text(bytes == nil ? "Your caption and settings are saved. Select the original video to retry." :
                    "Your caption and settings are saved. Retry with the same video to avoid duplicate uploads.")
                    .font(.callout).foregroundStyle(NexusTheme.secondary)
            }
            if let errorText { Text(errorText).foregroundStyle(NexusTheme.danger) }
            if busy { ProgressView(storingDraft ? "Saving private draft" : "Sending clip for review") }
            Section {
                Button(errorText != nil && bytes != nil ? "Retry submission" : "Submit for review") { send(forReview: true) }
                    .buttonStyle(StudioAction())
                    .accessibilityIdentifier("upload.submit")
                    .disabled(!ready)
                if !resuming && !draftSaved {
                    Button("Save private draft", systemImage: "tray.and.arrow.down") { send(forReview: false) }
                        .accessibilityIdentifier("upload.saveDraft").disabled(!ready)
                }
            } footer: {
                Text("Only send media you have permission to share. Saving a draft uploads it privately. Submit it for moderation before other players can see it.")
            }
        }
        .nexusReadingColumn()
        .scrollDismissesKeyboard(.interactively)
        .disabled(busy || restoring).navigationTitle(resuming ? "Resume upload" : "New highlight")
        .task {
            guard resuming, bytes == nil, !readingLibrary, document == nil else { return }
            restoring = true
            defer { restoring = false }
            do {
                let data = try await service.account.highlightMedia(id: id)
                try Task.checkCancellation()
                try FirebaseCommunityHighlights.checkMP4(data)
                bytes = data
                name = "Attached video"
            } catch is CancellationError { }
            catch { if !Task.isCancelled { errorText = "Couldn’t load a saved video. Select the original file to retry." } }
        }
        .navigationBarBackButtonHidden(busy)
        .onDisappear { previewing = false; sampleTask?.cancel(); loadingSample = false }
        .toolbar {
            if editingCaption {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { editingCaption = false }.accessibilityIdentifier("upload.dismissKeyboard")
                }
            }
        }
        .task(id: libraryItem) {
            guard let libraryItem else { readingLibrary = false; return }
            readingLibrary = true
            resetVideo()
            // Let a failed or cancelled import be selected again.
            defer { if !Task.isCancelled { readingLibrary = false; self.libraryItem = nil } }
            do {
                guard let video = try await libraryItem.loadTransferable(type: LibraryHighlight.self) else {
                    throw CaseServiceIssue.invalidInput("Choose a video from Photos.")
                }
                try Task.checkCancellation()
                try FirebaseCommunityHighlights.checkMP4(video.bytes)
                bytes = video.bytes; name = "Video from Photos"
            } catch { if !Task.isCancelled { errorText = LibraryHighlight.explain(error) } }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.mpeg4Movie]) { result in
            do {
                let url = try result.get()
                libraryItem = nil
                resetVideo()
                document = url
            } catch {
                if (error as NSError).code != NSUserCancelledError { errorText = "The selected file couldn’t be opened." }
            }
        }
        .task(id: document) {
            guard let document else { return }
            defer { if !Task.isCancelled { self.document = nil } }
            do {
                let video = try await LibraryHighlight.fromFiles(document)
                try Task.checkCancellation()
                try FirebaseCommunityHighlights.checkMP4(video.bytes)
                bytes = video.bytes
                name = "Video from Files"
            } catch { if !Task.isCancelled { errorText = LibraryHighlight.explain(error) } }
        }
    }

    private func resetVideo() {
        videoRevision = UUID()
        previewing = false
        bytes = nil
        name = ""
        errorText = nil
    }

    private func chooseSample(_ clip: GamingHighlight) {
        guard !busy, !loadingSample, !draftSaved, service.account.configuration.isEmulator else { return }
        libraryItem = nil
        resetVideo()
        let url = Bundle.main.url(forResource: clip.id, withExtension: "mp4")
            ?? Bundle.main.url(forResource: clip.id, withExtension: "mp4", subdirectory: "Media")
        guard let url else { errorText = "Sample unavailable. Choose another video."; return }
        loadingSample = true
        sampleTask = Task {
            defer { loadingSample = false }
            do {
                let file = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url) }.value
                try Task.checkCancellation()
                try FirebaseCommunityHighlights.checkMP4(file)
                bytes = file; name = clip.title; errorText = nil
                if !resuming && !submitted {
                    game = clip.game
                    if title.isEmpty { title = clip.title }
                }
            } catch {
                if !Task.isCancelled { errorText = "Sample unavailable. Choose another video." }
            }
        }
    }

    private func send(forReview: Bool) {
        guard let bytes, ready, let actor = service.account.identity?.userID else { return }
        previewing = false; editingCaption = false
        busy = true; errorText = nil; storingDraft = !forReview
        let link = showLive ? room.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        Task {
            defer { busy = false; storingDraft = false }
            do {
                guard service.account.identity?.userID == actor else { throw IdentityIssue.signInAgain }
                if forReview {
                    try await service.submit(id: id, title: title, game: game, allowComments: comments, lounge: link, bytes: bytes)
                    guard service.account.identity?.userID == actor else { return }
                    completed(); dismiss()
                } else {
                    try await service.saveDraft(id: id, title: title, game: game, allowComments: comments, lounge: link, bytes: bytes)
                    guard service.account.identity?.userID == actor else { return }
                    submitted = true; draftSaved = true
                }
            } catch {
                guard service.account.identity?.userID == actor else { return }
                errorText = error.localizedDescription
                if let existing = try? await service.clip(id.uuidString.lowercased()), existing.owner == actor { submitted = true }
            }
        }
    }
}

@MainActor
struct CommunityClipReview: View {
    let service: FirebaseCommunityHighlights
    @State private var clips: [CommunityHighlight] = []
    @State private var loaded = false
    @State private var busy = false
    @State private var notice: String?
    @State private var issue: String?
    @State private var decisionCount = 0
    @State private var rejection: CommunityHighlight?
    @State private var approval: CommunityHighlight?
    @State private var playing: String?
    @State private var playable: String?
    @State private var muted = true
    @State private var query = ""
    @State private var game = "All"
    @State private var oldest = false
    @State private var resets = 0
    @State private var next: FirebaseCommunityHighlights.ClipCursor?

    private var results: [CommunityHighlight] {
        let search = ReviewQuery(query)
        return clips.filter { (game == "All" || $0.game == game) && search.includes([$0.title, $0.game, $0.id]) }
    }

    private var filtered: Bool { game != "All" || !query.isEmpty || oldest }

    private func clear() {
        game = "All"
        query = ""
        oldest = false
        resets += 1
    }

    var body: some View {
        List {
            Section {
                StudioHeading(symbol: "play.rectangle", eyebrow: "Awaiting approval",
                              title: "\(clips.count) clips loaded",
                              detail: "Play the submitted video before approval. The creator sees any rejection feedback.")
                StudioFilters(choices: ["All"] + FirebaseCommunityHighlights.games, selection: $game, title: { $0 },
                              identifier: { "review.game." + $0 }, reset: resets)
                StudioQueueTools(count: results.count, unit: "matching", oldest: $oldest, active: filtered, clear: clear)
            }
            if let notice { NexusFeedback(message: notice) }
            if let issue {
                NexusFeedback(message: issue, problem: true)
            }
            if busy { ProgressView("Checking submissions") }
            if loaded && results.isEmpty {
                ContentUnavailableView {
                    Label(clips.isEmpty && next == nil ? "No clips awaiting review" : "No matching clips", systemImage: "film")
                } description: {
                    Text(next == nil ? "Try a different search or check back later." : "More records are available.")
                } actions: {
                    if filtered { Button("Clear filters", action: clear) }
                }
            }
            ForEach(results) { clip in clipSection(clip) }
            if next != nil { Button("Load more clips") { Task { await reload(more: true) } } }
            Button(issue == nil ? "Refresh clips" : "Retry") { Task { await reload() } }
        }
        .nexusReadingColumn()
        .navigationTitle("Review clips")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Search loaded clips")
        .scrollDismissesKeyboard(.interactively)
        .disabled(busy)
        .task(id: oldest) { await reload() }
        .onChange(of: game) { _, _ in stop() }
        .onChange(of: query) { _, _ in stop() }
        .onDisappear { stop() }
        .sensoryFeedback(.success, trigger: decisionCount)
        .studioSheet(item: $rejection, onDismiss: { Task { await reload() } }) { clip in
            ClipDecisionForm(clip: clip, service: service) {
                decisionCount += 1
                clips.removeAll { $0.id == clip.id }
                notice = "Clip rejected. The creator can review your feedback."
            }

        }
        .alert("Publish this clip?", isPresented: Binding(get: { approval != nil }, set: { if !$0 { approval = nil } }),
               presenting: approval) { clip in
            Button("Publish clip") { approve(clip) }
                .disabled(playable != clip.id || playing != clip.id || busy)
            Button("Cancel", role: .cancel) {}
        } message: { clip in
            Text("Signed-in players will be able to watch “\(clip.title)”.")
        }
    }

    private func clipSection(_ clip: CommunityHighlight) -> some View {
        Section(clip.game) {
            Text(clip.title).font(.headline)
            if playing == clip.id {
                UploadedClipPlayer(account: service.account, id: clip.id, active: true, muted: $muted) { ready in
                    if ready && playing == clip.id { playable = clip.id }
                    else if playable == clip.id { playable = nil }
                }
                Button("Close preview", action: stop)
            } else {
                Button("Preview clip", systemImage: "play.fill") {
                    stop()
                    playing = clip.id
                }.accessibilityIdentifier("review.preview." + clip.id)
            }
            if clip.owner != service.account.identity?.userID {
                Button("Approve clip") { approval = clip }
                    .accessibilityIdentifier("review.approve." + clip.id)
                    .disabled(playable != clip.id || playing != clip.id)
                Button("Reject clip", role: .destructive) { stop(); rejection = clip }
            } else {
                Label("Another moderator must review your clip.", systemImage: "person.2").font(.subheadline)
            }
        }
    }

    private func stop() {
        playing = nil
        playable = nil
        muted = true
        approval = nil
    }

    private func reload(more: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        stop()
        issue = nil
        do {
            let page = try await service.reviewPage(after: more ? next : nil, oldestFirst: oldest)
            if !more { clips = [] }
            let seen = Set(clips.map(\.id))
            clips += page.clips.filter { !seen.contains($0.id) }
            next = page.next
            loaded = true
        } catch is CancellationError {
        } catch {
            clips = []; next = nil; loaded = false
            issue = error.localizedDescription
        }
    }

    private func approve(_ clip: CommunityHighlight) {
        guard !busy, playable == clip.id, playing == clip.id, clips.contains(clip) else { return }
        busy = true
        stop()
        notice = nil
        issue = nil
        Task {
            do {
                try await service.decide(clip, approve: true)
                decisionCount += 1
                clips.removeAll { $0.id == clip.id }
                notice = "Clip published."
            } catch {
                issue = error.localizedDescription
                clips.removeAll { $0.id == clip.id }
                notice = nil
            }
            busy = false
        }
    }
}
