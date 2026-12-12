import Foundation
import SwiftUI

@MainActor
struct FeedView: View {
    let personaID: String
    let favouriteGames: [String]
    var preferences: NexusPreferences? = nil
    var initiallySaved = false
    var defaultMuted = true
    var onReport: ((NexusReportRequest) throws -> Void)? = nil

    var body: some View {
        HighlightFeedContent(personaID: personaID, preferences: preferences ?? .init(games: favouriteGames),
                             initiallySaved: initiallySaved, muted: defaultMuted, onReport: onReport)
            .id(personaID)
    }
}

private enum HighlightRoute: Identifiable {
    case comments(GamingHighlight), creator(GamingHighlight), report(GamingHighlight), draft

    var id: String {
        switch self {
        case .comments(let item): return "comments-" + item.id
        case .creator(let item): return "creator-" + item.id
        case .report(let item): return "report-" + item.id
        case .draft: return "draft"
        }
    }
}

@MainActor
private struct HighlightFeedContent: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: HighlightFeedViewModel
    @State private var savedOnly: Bool
    @State private var muted: Bool
    @State private var confirmingReset = false
    @State private var playingID: String?
    @State private var shown = false
    @State private var route: HighlightRoute?
    let personaID: String
    let preferences: NexusPreferences
    let defaultMuted: Bool
    let onReport: ((NexusReportRequest) throws -> Void)?

    init(personaID: String, preferences: NexusPreferences, initiallySaved: Bool, muted: Bool,
         onReport: ((NexusReportRequest) throws -> Void)?) {
        self.personaID = personaID
        self.preferences = preferences
        defaultMuted = muted
        self.onReport = onReport
        _model = State(initialValue: HighlightFeedViewModel(personaID: personaID))
        _savedOnly = State(initialValue: initiallySaved)
        _muted = State(initialValue: muted)
    }

    var body: some View {
        let ranked = model.ranked(preferences: preferences, savedOnly: savedOnly)
        VStack(spacing: 0) {
            Picker("Feed collection", selection: $savedOnly) {
                Text("For you").tag(false)
                Text("Saved").tag(true)
            }
            .pickerStyle(.segmented).padding(.horizontal).padding(.bottom, 8)

            if let message = model.message {
                VStack(alignment: .leading, spacing: 6) {
                    Label(message, systemImage: "exclamationmark.circle")
                    Button("Reload highlights") { model.load() }
                    if model.needsReactionReset {
                        Button("Reset saved reactions", role: .destructive) { confirmingReset = true }
                    }
                }
                .font(.callout).padding()
            }
            if !model.loaded && model.message == nil {
                ProgressView("Loading highlights").frame(maxHeight: .infinity)
            } else if model.loaded && ranked.isEmpty {
                ContentUnavailableView {
                    Label(savedOnly ? "No saved highlights" : "No highlights", systemImage: "bookmark")
                } description: {
                    Text(savedOnly ? "Save a play from For you to revisit it here." : "Check the feed again later.")
                } actions: {
                    if savedOnly { Button("Browse highlights") { savedOnly = false } }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 20) {
                        ForEach(ranked) { result in
                            let entry = result.entry
                            let match = result.match
                            VStack(alignment: .leading, spacing: 12) {
                                TacticalClipView(assetID: entry.id, title: entry.title,
                                                 active: shown && scenePhase == .active && route == nil,
                                                 selected: playingID == entry.id, muted: $muted,
                                                 activate: { playingID = entry.id })
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(entry.game.uppercased()).font(.caption.bold()).tracking(1.2)
                                        .foregroundStyle(NexusTheme.accent)
                                    Text(entry.title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                                    Button {
                                        route = .creator(entry)
                                    } label: { Label(entry.creator, systemImage: "person.crop.circle") }
                                    .font(.subheadline.weight(.semibold))
                                    Text(entry.summary).foregroundStyle(NexusTheme.secondary)
                                    if !match.reasons.isEmpty {
                                        Text(match.reasons.joined(separator: " · ")).font(.caption)
                                            .foregroundStyle(NexusTheme.secondary)
                                    }
                                    ViewThatFits(in: .horizontal) {
                                        HStack(spacing: 15) { actions(entry) }
                                        VStack(alignment: .leading, spacing: 3) { actions(entry) }
                                    }
                                }
                                .padding(.horizontal, 16).padding(.bottom, 12)
                            }
                            .frame(maxWidth: 720, alignment: .leading)
                            .background(NexusTheme.surface, in: RoundedRectangle(cornerRadius: 18))
                            .clipShape(RoundedRectangle(cornerRadius: 18))
                            .id(entry.id)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal).padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                }
                .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
                .onChange(of: savedOnly) { _, _ in playingID = nil }
            }
        }
        .navigationTitle("Highlights")
        .foregroundStyle(NexusTheme.text)
        .background(NexusTheme.background)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Prepare a clip", systemImage: "plus") { route = .draft }
            }
        }
        .sheet(item: $route) { destination in
            switch destination {
            case .comments(let entry):
                HighlightCommentsView(entry: entry, personaID: personaID, onReport: onReport)
            case .creator(let entry):
                HighlightCreatorView(entry: entry)
            case .report(let entry):
                if let onReport {
                    SocialReportSheet(subject: entry.title, evidence: entry.summary) { reason in
                        try onReport(.init(kind: .clip, subjectID: entry.id, reportedUser: entry.creator,
                                           reason: reason, evidence: entry.summary))
                    }
                }
            case .draft:
                ClipDraftView(personaID: personaID)
            }
        }
        .confirmationDialog("Reset this role’s likes and bookmarks?", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Reset reactions", role: .destructive) { model.resetUnreadableReactions() }
            Button("Cancel", role: .cancel) {}
        }
        .onAppear { shown = true; model.load() }
        .onDisappear { shown = false }
        .onChange(of: defaultMuted) { _, value in muted = value }
    }

    @ViewBuilder
    private func actions(_ entry: GamingHighlight) -> some View {
        let liked = model.interactions.liked.contains(entry.id)
        let saved = model.interactions.saved.contains(entry.id)
        Button {
            withAnimation(reduceMotion ? nil : .snappy) { model.toggle(.like, id: entry.id) }
        } label: {
            Label("\(entry.sampleLikes + (liked ? 1 : 0))", systemImage: liked ? "heart.fill" : "heart")
                .foregroundStyle(liked ? NexusTheme.danger : NexusTheme.text)
        }
        .accessibilityLabel(liked ? "Unlike \(entry.title)" : "Like \(entry.title)")
        .accessibilityValue("\(entry.sampleLikes + (liked ? 1 : 0)) likes")
        .frame(minHeight: 44)
        Button { model.toggle(.save, id: entry.id) } label: {
            Label(saved ? "Saved" : "Save", systemImage: saved ? "bookmark.fill" : "bookmark")
        }
        .accessibilityLabel(saved ? "Remove bookmark" : "Bookmark \(entry.title)")
        .frame(minHeight: 44)
        Button("Discuss", systemImage: "bubble.left") { route = .comments(entry) }
            .frame(minHeight: 44)
        if onReport != nil {
            Menu("More highlight actions", systemImage: "ellipsis.circle") {
                Button("Report highlight", systemImage: "flag") { route = .report(entry) }
            }
            .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
        }
    }
}

private struct HighlightCreatorView: View {
    let entry: GamingHighlight
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(entry.creator, systemImage: "person.crop.circle")
                        .font(.title2.bold())
                    LabeledContent("Game", value: entry.game)
                } header: { Text("Fictional creator") }
                Section {
                    Text(entry.title).font(.headline)
                    Text(entry.breakdown)
                } header: { Text("Featured play") } footer: { Text("Original NEXUS tactical animation with an editorial match breakdown.") }
            }
            .navigationTitle("Creator profile")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
