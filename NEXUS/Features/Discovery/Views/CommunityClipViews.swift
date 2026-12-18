import SwiftUI
import Combine
import AVKit
import UniformTypeIdentifiers

@MainActor
struct UploadedClipPlayer: View {
    let account: FirebaseIdentityService
    let id: String
    let active: Bool
    @Binding var muted: Bool
    @State private var player: AVPlayer?
    @State private var file: URL?
    @State private var errorText: String?
    @State private var attempt = 0
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if let errorText {
                VStack { Text(errorText).font(.caption); Button("Retry playback") { attempt += 1 } }
            } else if let player {
                VideoPlayer(player: player).accessibilityLabel("Highlight video")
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
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
        errorText = nil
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
                Button(name.isEmpty ? "Choose an MP4" : name) { picking = true }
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
            }.disabled(bytes == nil || !(1...80).contains(title.trimmingCharacters(in: .whitespacesAndNewlines).count))
        }
        .disabled(busy).navigationTitle("Upload clip")
        .fileImporter(isPresented: $picking, allowedContentTypes: [.mpeg4Movie]) { result in
            do {
                let url = try result.get()
                let granted = url.startAccessingSecurityScopedResource()
                defer { if granted { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: FirebaseCommunityHighlights.maxBytes + 1) ?? Data()
                try FirebaseCommunityHighlights.checkMP4(data)
                bytes = data; name = url.lastPathComponent; errorText = nil
            } catch {
                if (error as NSError).code != NSUserCancelledError { errorText = error.localizedDescription }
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
    @State private var playing: String?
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
                        UploadedClipPlayer(account: service.account, id: clip.id, active: true, muted: $muted)
                        Toggle("Mute playback", isOn: $muted)
                    } else { Button("Preview clip") { playing = clip.id } }
                    if clip.owner != service.account.identity?.userID {
                        Button("Approve clip") { act(clip, approve: true) }.disabled(playing != clip.id)
                        Button("Reject clip", role: .destructive) { act(clip, approve: false) }
                    } else { Text("Another moderator must review your clip.").font(.caption) }
                }
            }
            Button("Refresh clips") { Task { await reload() } }
        }.navigationTitle("Review clips").disabled(busy).task { await reload() }
    }

    private func reload() async {
        busy = true; defer { busy = false }
        do { clips = try await service.pending(); loaded = true }
        catch { notice = error.localizedDescription }
    }
    private func act(_ clip: CommunityHighlight, approve: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            do {
                try await service.decide(clip, approve: approve)
                playing = nil; notice = approve ? "Clip published." : "Clip rejected."
                await reload()
            } catch { notice = error.localizedDescription }
            busy = false
        }
    }
}
