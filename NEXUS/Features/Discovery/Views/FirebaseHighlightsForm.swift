import SwiftUI

@MainActor
struct FirebaseHighlightsForm: View {
    let model: FirebaseWorkspaceModel
    let report: (GamingHighlight) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var savedOnly = false
    @State private var muted = true
    @State private var playingID: String?
    @State private var preferences: SquadPreferences?
    @State private var reactions = HighlightInteractions()

    var body: some View {
        Section {
            Picker("Show highlights", selection: $savedOnly) {
                Text("For you").tag(false)
                Text("Bookmarks").tag(true)
            }.pickerStyle(.segmented)
            Button("Refresh highlights", action: reload)
        }.task { if preferences == nil { reload() } }

        if let preferences {
            let clips = RankedHighlight.feed(LocalHighlightRepository.catalog, interactions: reactions,
                                             preferences: preferences.matching, savedOnly: savedOnly)
            if clips.isEmpty { Section { Text("Bookmark a highlight to see it here.") } }
            ForEach(clips) { ranked in
                let clip = ranked.entry
                Section {
                    TacticalClipView(assetID: clip.id, title: clip.title, active: scenePhase == .active,
                                    selected: playingID == clip.id, muted: $muted, activate: { playingID = clip.id },
                                    bundledPlaybackOnly: true)
                    Text(clip.title).font(.headline)
                    Text(clip.summary).foregroundStyle(.secondary)
                    if !ranked.match.reasons.isEmpty {
                        Text(ranked.match.reasons.joined(separator: " · ")).font(.caption)
                    }
                    reactionButton(.like, clip)
                    reactionButton(.save, clip)
                    Button("Report highlight", systemImage: "flag") { report(clip) }
                } header: {
                    Text(clip.game + " · " + clip.creator)
                }
            }
        }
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
            preferences = settings.squad
            reactions = interactions
            return nil
        }
    }
}
