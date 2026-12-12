import SwiftUI

@MainActor
struct FeedView: View {
    let personaID: String
    let favouriteGames: [String]

    var body: some View {
        HighlightFeedContent(personaID: personaID, favouriteGames: favouriteGames)
            .id(personaID)
    }
}

@MainActor
private struct HighlightFeedContent: View {
    @State private var model: HighlightFeedViewModel
    @State private var savedOnly = false
    @State private var confirmingReset = false
    let favouriteGames: [String]

    init(personaID: String, favouriteGames: [String]) {
        _model = State(initialValue: HighlightFeedViewModel(personaID: personaID))
        self.favouriteGames = favouriteGames
    }

    var body: some View {
        let entries = model.visible(favouriteGames: favouriteGames, savedOnly: savedOnly)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                Picker("Feed collection", selection: $savedOnly) {
                    Text("For you").tag(false)
                    Text("Saved").tag(true)
                }
                .pickerStyle(.segmented)
                Text("Fictional match stories · Local previews")
                    .font(.subheadline).foregroundStyle(NexusTheme.secondary)
                if let message = model.message {
                    NexusCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Label(message, systemImage: "exclamationmark.circle")
                            Button("Reload highlights") { model.load() }
                                .buttonStyle(.bordered)
                            if model.needsReactionReset {
                                Button("Reset saved reactions", role: .destructive) { confirmingReset = true }
                                    .confirmationDialog(
                                        "Reset this role’s likes and bookmarks?", isPresented: $confirmingReset,
                                        titleVisibility: .visible
                                    ) {
                                        Button("Reset reactions", role: .destructive) { model.resetUnreadableReactions() }
                                        Button("Cancel", role: .cancel) {}
                                    } message: {
                                        Text("This clears saved reactions for this demo role on this device.")
                                    }
                            }
                        }
                    }
                }
                if model.loaded && entries.isEmpty {
                    ContentUnavailableView {
                        Label(savedOnly ? "No saved highlights" : "No highlights", systemImage: "bookmark")
                    } description: {
                        Text(savedOnly ? "Save a highlight from For you to read it here." : "Check the feed again later.")
                    } actions: {
                        if savedOnly {
                            Button("Browse highlights") { savedOnly = false }
                        }
                    }
                } else if model.loaded {
                    ForEach(entries) { entry in
                        HighlightCard(
                            entry: entry, favourite: entry.matchesFavourite(favouriteGames),
                            liked: model.interactions.liked.contains(entry.id),
                            saved: model.interactions.saved.contains(entry.id),
                            like: { model.toggle(.like, id: entry.id) },
                            save: { model.toggle(.save, id: entry.id) }
                        )
                    }
                } else if model.message == nil {
                    ProgressView("Loading highlights")
                }
            }
            .padding().frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .background(NexusTheme.background)
        .foregroundStyle(NexusTheme.text)
        .navigationTitle("Highlights")
        .onAppear { model.load() }
    }
}

@MainActor
private struct HighlightCard: View {
    let entry: GamingHighlight
    let favourite: Bool
    let liked: Bool
    let saved: Bool
    let like: () -> Void
    let save: () -> Void
    @State private var expanded = false

    var body: some View {
        NexusCard {
            VStack(alignment: .leading, spacing: 12) {
                Label(entry.game.uppercased(), systemImage: entry.symbol)
                    .font(.caption.bold()).tracking(1.2)
                    .foregroundStyle(NexusTheme.accent)
                Text(entry.title)
                    .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Label(entry.creator, systemImage: "person.crop.circle")
                    .font(.subheadline).foregroundStyle(NexusTheme.secondary)
                Text(entry.summary)
                if favourite { NexusBadge("Matches a favourite game") }
                DisclosureGroup("Match breakdown", isExpanded: $expanded) {
                    Text(entry.breakdown)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                }
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { actions }
                    VStack(alignment: .leading, spacing: 8) { actions }
                }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        Button(action: like) {
            Label("\(entry.sampleLikes + (liked ? 1 : 0))", systemImage: liked ? "heart.fill" : "heart")
        }
        .accessibilityLabel(liked ? "Unlike \(entry.title)" : "Like \(entry.title)")
        .accessibilityValue("\(entry.sampleLikes + (liked ? 1 : 0)) likes")
        .buttonStyle(.bordered)
        Button(action: save) {
            Label(saved ? "Saved" : "Save", systemImage: saved ? "bookmark.fill" : "bookmark")
        }
        .accessibilityValue(saved ? "Saved" : "Not saved")
        .accessibilityLabel(saved ? "Remove \(entry.title) from saved" : "Save \(entry.title)")
        .buttonStyle(.bordered)
    }
}
