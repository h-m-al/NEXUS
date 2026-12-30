import Foundation
import SwiftUI

/// This screen stays alive while the feed is off screen. Keep the same account
/// state current so approval, withdrawal and rejection are visible here, too.
@MainActor
struct CommunityUploadHistory: View {
    let service: FirebaseCommunityHighlights
    let state: FirebaseReelsSession
    let submitted: () -> Void
    @State private var withdrawing: CommunityHighlight?
    @State private var busy = false
    @State private var issue: String?
    @State private var notice: String?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        List {
            if !state.uploads.isEmpty {
                Section {
                    let queued = state.uploads.filter { $0.status == "pending" }.count
                    StudioHeading(symbol: "tray.full", eyebrow: "Creator library",
                        title: queued == 0 ? "No clips awaiting review" : queued == 1 ? "1 clip awaiting review" : "\(queued) clips awaiting review",
                        detail: "Drafts stay out of the feed. You can resume them here.")
                }.listRowBackground(NexusTheme.surface)
            }
            if let problem = issue ?? state.loadIssue {
                Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(NexusTheme.danger)
                Button("Refresh uploads") { Task { await refresh() } }
            }
            if let notice { Label(notice, systemImage: "checkmark.circle").font(.callout) }
            if busy || state.loading { ProgressView("Updating uploads") }
            if state.loaded && state.uploads.isEmpty {
                ContentUnavailableView("No uploads yet", systemImage: "tray",
                    description: Text("Upload a clip from Reels. You can follow its review here."))
            }
            ForEach(state.uploads) { clip in
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(clip.title).font(.headline)
                        Label(clip.statusLabel, systemImage: symbol(clip.status))
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("upload.status." + clip.id)
                            .foregroundStyle(clip.status == "approved" ? NexusTheme.accent : NexusTheme.secondary)
                        if let feedback = clip.feedback {
                            Text("Moderator’s feedback").font(.subheadline.bold())
                            Text(feedback).textSelection(.enabled)
                        }
                    }.padding(.vertical, 4)
                    if clip.status == "draft" {
                        NavigationLink("Resume upload") {
                            CommunityClipComposer(service: service, draft: clip, completed: submitted)
                        }.accessibilityIdentifier("upload.resume." + clip.id)
                    }
                    if clip.mayWithdraw {
                        Button(clip.status == "draft" ? "Discard draft" : "Withdraw clip", role: .destructive) {
                            withdrawing = clip
                        }
                    }
                } header: { Text(clip.game) }
            }
        }
        .disabled(busy)
        .nexusReadingColumn()
        .navigationTitle("My uploads")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await refresh() }
        .task(id: phase == .active) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                if !busy && withdrawing == nil && !state.loading {
                    await state.refresh(service.account, polling: state.loaded && state.loadIssue == nil)
                }
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
            }
        }
        .alert("Withdraw this highlight?", isPresented: Binding(get: { withdrawing != nil },
               set: { if !$0 { withdrawing = nil } }), presenting: withdrawing) { clip in
            Button("Withdraw", role: .destructive) { Task { await withdraw(clip) } }
            Button("Cancel", role: .cancel) {}
        } message: { clip in
            Text("“" + clip.title + "” will leave Reels and the review queue. New playback requests will be blocked. Your upload record and any stored video will be retained. You can’t undo this.")
        }
    }

    private func symbol(_ status: String) -> String {
        switch status {
        case "approved": "checkmark.seal.fill"
        case "pending": "clock"
        case "draft": "doc"
        case "withdrawn": "archivebox"
        default: "exclamationmark.circle"
        }
    }

    private func refresh() async {
        guard !busy else { return }
        issue = nil
        await state.refresh(service.account)
    }

    private func withdraw(_ clip: CommunityHighlight) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        notice = nil
        issue = nil
        do {
            try await service.withdraw(clip)
            notice = "Highlight withdrawn."
        } catch { issue = error.localizedDescription }
        await state.refresh(service.account)
    }
}

@MainActor
struct ClipDecisionForm: View {
    let clip: CommunityHighlight
    let service: FirebaseCommunityHighlights
    let completed: () -> Void
    @State private var feedback = ""
    @State private var confirmRejection = false
    @State private var busy = false
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss
    private var clean: String { feedback.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section(clip.game) { Text(clip.title).font(.headline) }
                Section {
                    TextField("What needs to change?", text: $feedback, axis: .vertical).lineLimit(3...8)
                    Text("\(clean.unicodeScalars.count) / 300").font(.caption.monospacedDigit())
                    if let issue { Text(issue).foregroundStyle(NexusTheme.danger) }
                    if busy { ProgressView("Recording decision") }
                    Button("Reject and send feedback", role: .destructive) { confirmRejection = true }
                        .disabled(ReviewQuery.reason(clean) == nil || clean.unicodeScalars.count > 300)
                        .alert("Decline this submission?", isPresented: $confirmRejection) {
                            Button("Reject clip", role: .destructive) { Task { await reject() } }
                            Button("Cancel", role: .cancel) {}
                        } message: { Text(clean) }
                } header: { Text("Reason for rejection") } footer: {
                    Text("Use 8–300 characters. The creator will see this message in My uploads. Avoid private details about other players.")
                }
            }
            .nexusReadingColumn().disabled(busy).scrollDismissesKeyboard(.interactively)
            .navigationTitle("Reject clip").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) } }
            .interactiveDismissDisabled(busy)
        }
    }

    private func reject() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await service.decide(clip, approve: false, feedback: clean)
            completed()
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}
