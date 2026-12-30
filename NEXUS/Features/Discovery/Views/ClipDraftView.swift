import AVFoundation
import Foundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct ClipDraftView: View {
    let personaID: String
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var saved: HighlightDraft?
    @State private var choice: HighlightDraft?
    @State private var picking = false
    @State private var loading = false
    @State private var accessibleStore = false
    @State private var failure: String?
    @State private var confirmingDelete = false
    @State private var confirmingDiscard = false
    @State private var loadTask: Task<Void, Never>?
    @State private var savedFeedback = false

    private var store: LocalHighlightDiscussion { LocalHighlightDiscussion(personaID: personaID) }

    private var hasUnsavedChanges: Bool {
        guard var candidate = choice else { return false }
        candidate.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return candidate != saved
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    StudioHeading(symbol: "film", eyebrow: "Offline demo", title: "Keep a clip idea",
                        detail: "Save the title and file details here. The original stays in Files. Nothing is uploaded.")
                }.listRowBackground(NexusTheme.surface)
                Section {
                    Button(choice == nil ? "Choose a video" : "Choose another video",
                           systemImage: "film", action: { picking = true })
                        .disabled(loading || !accessibleStore)
                    if loading { ProgressView("Inspecting video") }
                    if let choice {
                        LabeledContent("File", value: choice.fileName)
                        LabeledContent("Duration", value: Duration.seconds(choice.duration).formatted(.time(pattern: .minuteSecond)))
                        LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: choice.byteCount, countStyle: .file))
                    }
                } header: { Text("Video file") }
                  footer: { Text("MP4 or MOV, up to 3 minutes and 100 MB.") }
                if choice != nil {
                    Section("Draft title") {
                        TextField("Name this highlight", text: $title)
                        Button("Save local draft", action: save)
                            .buttonStyle(StudioAction()).accessibilityIdentifier("draft.save")
                            .disabled(loading || !accessibleStore)
                    }
                }
                if savedFeedback && !hasUnsavedChanges { Label("Draft saved on this device", systemImage: "checkmark.circle") }
                if let failure {
                    Section {
                        Text(failure).foregroundStyle(NexusTheme.danger)
                        if !accessibleStore { Button("Retry", action: loadDraft) }
                    }
                }
                if saved != nil {
                    Button("Delete local draft", role: .destructive) { confirmingDelete = true }
                }
            }
            .nexusReadingColumn(maximum: 620).scrollDismissesKeyboard(.interactively)
            .navigationTitle("Clip draft")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if hasUnsavedChanges { confirmingDiscard = true } else { dismiss() }
                    }
                }
            }
            .interactiveDismissDisabled(hasUnsavedChanges)
            .alert("Discard unsaved edits?", isPresented: $confirmingDiscard) {
                Button("Keep editing", role: .cancel) {}
                Button("Discard edits", role: .destructive) { dismiss() }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.mpeg4Movie, .quickTimeMovie]) { result in
                switch result {
                case .success(let url):
                    loadTask?.cancel()
                    loadTask = Task { await inspect(url) }
                case .failure(let error):
                    if (error as NSError).code != NSUserCancelledError { failure = error.localizedDescription }
                }
            }
            .confirmationDialog("Delete the saved clip draft?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete draft", role: .destructive) {
                    do { try store.setDraft(nil); loadDraft() }
                    catch { failure = error.localizedDescription }
                }
                Button("Cancel", role: .cancel) {}
            }
            .onAppear { if !accessibleStore { loadDraft() } }
            .onDisappear { loadTask?.cancel() }
        }
    }

    private func loadDraft() {
        do {
            saved = try store.draft()
            choice = saved
            title = saved?.title ?? ""
            accessibleStore = true
            savedFeedback = false
            failure = nil
        } catch { accessibleStore = false; failure = error.localizedDescription }
    }

    private func inspect(_ url: URL) async {
        loading = true
        savedFeedback = false
        defer { loading = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard info.isRegularFile == true, let size = info.fileSize, (1...100_000_000).contains(size) else {
                throw SocialError.invalidMedia
            }
            let asset = AVURLAsset(url: url)
            let playable = try await asset.load(.isPlayable)
            let duration = try await asset.load(.duration)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            try Task.checkCancellation()
            guard playable && !tracks.isEmpty else { throw SocialError.invalidMedia }
            let proposal = HighlightDraft(title: String(url.deletingPathExtension().lastPathComponent.prefix(80))
                .trimmingCharacters(in: .whitespacesAndNewlines), fileName: url.lastPathComponent,
                duration: duration.seconds, byteCount: Int64(size))
            try proposal.validate()
            choice = proposal
            title = proposal.title
            failure = nil
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func save() {
        guard var draft = choice else { return }
        draft.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try store.setDraft(draft)
            saved = draft
            choice = draft
            title = draft.title
            savedFeedback = true
            failure = nil
        } catch { failure = error.localizedDescription }
    }
}
