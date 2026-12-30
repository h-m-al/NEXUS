import Foundation
import SwiftUI

@MainActor
struct HighlightCommentsView: View {
    let entry: GamingHighlight
    let personaID: String
    let onReport: LocalReportAction?
    @Environment(\.dismiss) private var dismiss
    @State private var comments: [HighlightComment] = []
    @State private var draft = ""
    @State private var reporting: HighlightComment?
    @State private var failure: String?
    @State private var loaded = false

    private var store: LocalHighlightDiscussion { LocalHighlightDiscussion(personaID: personaID) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    StudioHeading(symbol: "bubble.left.and.bubble.right", eyebrow: entry.game, title: entry.title,
                        detail: "Comments stay with the demo roles on this device.")
                }
                Section("Discussion") {
                    if loaded && comments.isEmpty { Text("Be the first to discuss this play.").foregroundStyle(NexusTheme.secondary) }
                    ForEach(comments) { comment in
                        VStack(alignment: .leading, spacing: 5) {
                            StudioPair {
                                Text(comment.author.title).font(.headline)
                            } second: {
                                Text(comment.postedAt, format: .dateTime.month().day().hour().minute())
                                    .font(.caption).foregroundStyle(NexusTheme.secondary)
                            }
                            Text(comment.body).textSelection(.enabled)
                            if onReport != nil && comment.author.rawValue != personaID {
                                Button("Report comment", systemImage: "flag") { reporting = comment }
                                    .font(.caption)
                            }
                        }
                    }
                }
                if let failure {
                    Section {
                        Text(failure).foregroundStyle(NexusTheme.danger)
                        Button("Retry loading comments", action: reload)
                    }
                }
                Section {
                    TextField("Add a comment", text: $draft, axis: .vertical).lineLimit(2...5)
                    Button("Post comment") {
                        do { try store.post(draft, to: entry.id); draft = ""; reload() }
                        catch { failure = error.localizedDescription }
                    }
                    .buttonStyle(StudioAction()).accessibilityIdentifier("demo.comment.post")
                    .disabled(!loaded || !(1...500).contains(draft.trimmingCharacters(in: .whitespacesAndNewlines).count))
                    Text("\(draft.count) / 500").font(.caption.monospacedDigit()).foregroundStyle(NexusTheme.secondary)
                }
            }
            .nexusReadingColumn(maximum: 620).scrollDismissesKeyboard(.interactively)
            .navigationTitle("Comments")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear(perform: reload)
            .refreshable { reload() }
            .studioSheet(item: $reporting) { comment in
                if let onReport {
                    SocialReportSheet(subject: "Comment on \(entry.title)", evidence: String(comment.body.prefix(400))) { reason in
                        try onReport(.init(kind: .comment, subjectID: "comment-" + comment.id.uuidString,
                                           reportedUser: comment.author.rawValue, reason: reason,
                                           evidence: String(comment.body.prefix(400))))
                    }
                }
            }
        }
    }

    private func reload() {
        do { comments = try store.comments(for: entry.id); loaded = true; failure = nil }
        catch { comments = []; loaded = false; failure = error.localizedDescription }
    }
}
