import SwiftUI
import Combine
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
    var readiness: (Bool) -> Void = { _ in }
    @State private var player: AVPlayer?
    @State private var file: URL?
    @State private var errorText: String?
    @State private var attempt = 0
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if let errorText {
                VStack { Text(errorText).font(.caption); Button("Retry playback") { attempt += 1 } }
            } else if let player, let item = player.currentItem {
                VideoPlayer(player: player).accessibilityLabel("Highlight video")
                    .onReceive(item.publisher(for: \.status).receive(on: RunLoop.main)) { status in
                        guard self.player?.currentItem === item else { return }
                        readiness(status == .readyToPlay)
                        if status == .failed { stop(); errorText = "This MP4 could not be played." }
                    }
            } else if active { ProgressView("Loading clip") }
        }
        .aspectRatio(1.6, contentMode: .fit)
        .task(id: active && phase == .active ? attempt : -1) {
            stop()
            guard active, phase == .active, let key = UUID(uuidString: id) else { return }
            do {
                let data = try await account.highlightMedia(id: key)
                try FirebaseCommunityHighlights.checkMP4(data)
                try Task.checkCancellation()
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
                try data.write(to: url, options: [.atomic, .completeFileProtection])
                file = url
                let next = AVPlayer(url: url)
                next.isMuted = muted
                player = next
                next.play()
            } catch is CancellationError { }
            catch { if !Task.isCancelled { errorText = error.localizedDescription } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)) { notification in
            if let item = notification.object as? AVPlayerItem, item === player?.currentItem {
                stop(); errorText = "This MP4 could not be played."
            }
        }
        .onChange(of: muted) { _, value in player?.isMuted = value }
        .onDisappear { stop() }
    }

    private func stop() {
        readiness(false)
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        if let file { try? FileManager.default.removeItem(at: file) }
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
            let source = received.file
            let asset = AVURLAsset(url: source)
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0, duration <= 180 else { throw Issue.length }
            if source.pathExtension.lowercased() == "mp4",
               let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               (12...(8 * 1024 * 1024)).contains(size) {
                return LibraryHighlight(bytes: try Data(contentsOf: source))
            }
            let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
            defer { try? FileManager.default.removeItem(at: output) }
            guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetMediumQuality),
                  session.supportedFileTypes.contains(.mp4) else { throw Issue.conversion }
            session.metadata = []
            session.fileLengthLimit = 8 * 1024 * 1024
            try await session.export(to: output, as: .mp4)
            let size = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let exportedDuration = try await AVURLAsset(url: output).load(.duration).seconds
            guard (12...(8 * 1024 * 1024)).contains(size), abs(exportedDuration - duration) < 0.25 else { throw Issue.size }
            return LibraryHighlight(bytes: try Data(contentsOf: output))
        }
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
    @State private var readingLibrary = false
    @State private var bytes: Data?
    @State private var name = ""
    @State private var busy = false
    @State private var errorText: String?
    @State private var submitted = false
    let resuming: Bool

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
            Section("New highlight") {
                PhotosPicker("Choose from Photos", selection: $libraryItem, matching: .videos)
                Button("Choose MP4 from Files") { picking = true }.disabled(readingLibrary)
                if service.account.configuration.isEmulator {
                    Menu("Choose a sample clip") {
                        ForEach(LocalHighlightRepository.catalog) { clip in
                            Button(clip.title) { chooseSample(clip) }
                        }
                    }.disabled(readingLibrary)
                }
                if readingLibrary { ProgressView("Preparing video") }
                if !name.isEmpty { Text(name).font(.caption) }
                Text("Up to 8 MiB").font(.caption).foregroundStyle(.secondary)
                TextField("Caption", text: $title, axis: .vertical).disabled(resuming || submitted)
                Picker("Game", selection: $game) {
                    ForEach(FirebaseCommunityHighlights.games, id: \.self) { Text($0) }
                }.disabled(resuming || submitted)
                Toggle("Allow comments", isOn: $comments).disabled(resuming || submitted)
                Toggle("Show LIVE badge", isOn: $showLive).disabled(resuming || submitted)
                if showLive {
                    TextField("Public lounge you joined", text: $room).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .disabled(resuming || submitted)
                }
            }
            if resuming || submitted {
                Text("Your caption and settings are saved. Select the original video again to retry this upload.")
                    .font(.callout).foregroundStyle(NexusTheme.secondary)
            }
            if let errorText { Text(errorText).foregroundStyle(NexusTheme.danger) }
            if busy { ProgressView("Sending clip") }
            Button("Submit for review") {
                guard let bytes, !busy else { return }
                busy = true; errorText = nil
                Task {
                    do {
                        try await service.submit(id: id, title: title, game: game, allowComments: comments, lounge: showLive ? room.trimmingCharacters(in: .whitespacesAndNewlines) : nil, bytes: bytes)
                        completed(); dismiss()
                    } catch {
                        errorText = error.localizedDescription
                        submitted = (try? await service.clip(id.uuidString.lowercased())) != nil
                    }
                    busy = false
                }
            }.disabled(readingLibrary || bytes == nil || !(1...80).contains(title.trimmingCharacters(in: .whitespacesAndNewlines).count))
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(busy).navigationTitle("New highlight")
        .navigationBarBackButtonHidden(busy)
        .task(id: libraryItem) {
            guard let libraryItem else { readingLibrary = false; return }
            readingLibrary = true
            bytes = nil; name = ""; errorText = nil
            defer { if !Task.isCancelled { readingLibrary = false } }
            do {
                guard let video = try await libraryItem.loadTransferable(type: LibraryHighlight.self) else {
                    throw CaseServiceIssue.invalidInput("Choose a video from Photos.")
                }
                try Task.checkCancellation()
                try FirebaseCommunityHighlights.checkMP4(video.bytes)
                bytes = video.bytes; name = "Video from Photos"
            } catch { if !Task.isCancelled { errorText = error.localizedDescription } }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.mpeg4Movie]) { result in
            do {
                let url = try result.get()
                // Never submit an earlier choice after a replacement failed to open.
                libraryItem = nil; bytes = nil; name = ""
                let granted = url.startAccessingSecurityScopedResource()
                defer { if granted { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: FirebaseCommunityHighlights.maxBytes + 1) ?? Data()
                try FirebaseCommunityHighlights.checkMP4(data)
                libraryItem = nil; bytes = data; name = url.lastPathComponent; errorText = nil
            } catch {
                if (error as NSError).code != NSUserCancelledError { errorText = error.localizedDescription }
            }
        }
    }
    private func chooseSample(_ clip: GamingHighlight) {
        libraryItem = nil; bytes = nil; name = ""
        let url = Bundle.main.url(forResource: clip.id, withExtension: "mp4")
            ?? Bundle.main.url(forResource: clip.id, withExtension: "mp4", subdirectory: "Media")
        guard let url, let file = try? Data(contentsOf: url) else {
            errorText = "Sample unavailable. Choose another video."
            return
        }
        libraryItem = nil; bytes = file; name = clip.title; errorText = nil
        if !resuming && !submitted {
            game = clip.game
            if title.isEmpty { title = clip.title }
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
    @State private var decisionCount = 0
    @State private var rejection: CommunityHighlight?
    @State private var playing: String?
    @State private var playable: String?
    @State private var muted = true

    var body: some View {
        List {
            if let notice { Text(notice) }
            if busy { ProgressView() }
            if loaded && clips.isEmpty { Text("No clips await review.") }
            ForEach(clips) { clip in
                Section(clip.game) {
                    Text(clip.title).font(.headline)
                    if playing == clip.id {
                        UploadedClipPlayer(account: service.account, id: clip.id, active: true, muted: $muted) { ready in
                            if ready && playing == clip.id { playable = clip.id }
                            else if playable == clip.id { playable = nil }
                        }
                        Toggle("Mute playback", isOn: $muted)
                    } else { Button("Preview clip") { playable = nil; playing = clip.id } }
                    if clip.owner != service.account.identity?.userID {
                        Button("Approve clip") { act(clip, approve: true) }.disabled(playable != clip.id)
                        Button("Reject clip", role: .destructive) { rejection = clip }
                    } else { Text("Another moderator must review your clip.").font(.caption) }
                }
            }
            Button("Refresh clips") { Task { await reload() } }
        }.navigationTitle("Review clips").disabled(busy).task { await reload() }
        .sensoryFeedback(.success, trigger: decisionCount)
        .confirmationDialog("Reject this clip?", isPresented: Binding(
            get: { rejection != nil }, set: { if !$0 { rejection = nil } }), titleVisibility: .visible,
            presenting: rejection) { clip in
                Button("Reject clip", role: .destructive) { act(clip, approve: false) }
                Button("Cancel", role: .cancel) {}
            } message: { clip in Text("The creator will see that “" + clip.title + "” was rejected.") }
    }

    private func reload() async {
        busy = true; defer { busy = false }
        do { clips = try await service.pending(); loaded = true }
        catch { notice = error.localizedDescription }
    }
    private func act(_ clip: CommunityHighlight, approve: Bool) {
        guard !busy, !approve || (playable == clip.id && playing == clip.id) else { return }
        busy = true
        Task {
            do {
                try await service.decide(clip, approve: approve)
                decisionCount += 1
                clips.removeAll { $0.id == clip.id }
                playing = nil; playable = nil; notice = approve ? "Clip published." : "Clip rejected."
                await reload()
            } catch { notice = error.localizedDescription }
            busy = false
        }
    }
}
