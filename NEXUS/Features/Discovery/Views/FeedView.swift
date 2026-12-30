import Foundation
import SwiftUI

@MainActor
struct FeedView: View {
    let personaID: String
    let favouriteGames: [String]
    var preferences: NexusPreferences? = nil
    var initiallySaved = false
    var defaultMuted = true
    var onReport: LocalReportAction? = nil
    var findTeam: ((CommunityGame) -> Void)? = nil
    let savedAnchor: Binding<String?>
    let positions: ReelPositions

    var body: some View {
        HighlightFeedContent(personaID: personaID, preferences: preferences ?? .init(games: favouriteGames),
                             initiallySaved: initiallySaved, muted: defaultMuted, onReport: onReport, findTeam: findTeam,
                             savedAnchor: savedAnchor, positions: positions)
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
    @Environment(\.nexusQuietMotion) private var quiet
    @State private var model: HighlightFeedViewModel
    @State private var savedOnly: Bool
    @State private var muted: Bool
    @State private var confirmingReset = false
    @State private var playback = ClipPlayback()
    @State private var order = HighlightOrder()
    @State private var anchor: String?
    @State private var confirmations = 0
    @State private var shown = false
    @State private var route: HighlightRoute?
    let personaID: String
    let preferences: NexusPreferences
    let defaultMuted: Bool
    let onReport: LocalReportAction?
    let findTeam: ((CommunityGame) -> Void)?
    let savedAnchor: Binding<String?>
    let positions: ReelPositions

    init(personaID: String, preferences: NexusPreferences, initiallySaved: Bool, muted: Bool,
         onReport: LocalReportAction?, findTeam: ((CommunityGame) -> Void)?,
         savedAnchor: Binding<String?>, positions: ReelPositions) {
        self.personaID = personaID
        self.preferences = preferences
        defaultMuted = muted
        self.onReport = onReport
        self.findTeam = findTeam
        self.savedAnchor = savedAnchor
        self.positions = positions
        _model = State(initialValue: HighlightFeedViewModel(personaID: personaID))
        _savedOnly = State(initialValue: initiallySaved)
        _muted = State(initialValue: muted)
    }

    var body: some View {
        let all = model.ranked(preferences: preferences, savedOnly: false)
        let ranked = order.items(all).filter { !savedOnly || model.interactions.saved.contains($0.id) }
        VStack(spacing: 0) {
            Picker("Feed collection", selection: $savedOnly) {
                Text("For you").tag(false)
                Text("Saved").tag(true)
            }
            .nexusSelection().padding(.horizontal).padding(.bottom, 8)

            if let message = model.message, model.retryChange == nil {
                VStack(alignment: .leading, spacing: 6) {
                    Label(message, systemImage: "exclamationmark.circle")
                    Button("Reload highlights") { model.load() }
                    if model.needsReactionReset {
                        Button("Reset saved reactions", role: .destructive) { confirmingReset = true }
                    }
                }
                .font(.callout).padding()
            }
            if let retry = model.retryChange, !ranked.contains(where: { $0.id == retry.id }) {
                Button("Retry unsaved change", action: model.retry).frame(minHeight: 44)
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
            } else if model.loaded {
                StudioReelDeck(anchor: savedOnly ? savedAnchor : $anchor) {
                    ForEach(ranked) { result in
                        let entry = result.entry
                        HighlightCard(result: result, canReport: onReport != nil, reportAction: {
                            guard onReport != nil else { return }
                            playback.stop()
                            route = .report(entry)
                        }, shareInInbox: nil) {
                            TacticalClipView(assetID: entry.id, title: entry.title,
                                             active: shown && scenePhase == .active && route == nil && !confirmingReset,
                                             selected: playback.selection == entry.id, muted: $muted,
                                             activate: { playback.play(entry.id) },
                                             bundledPlaybackOnly: true, positions: positions)
                        } creator: {
                            Button { route = .creator(entry) } label: {
                                Label(entry.creator, systemImage: "person.crop.circle")
                                    .frame(minHeight: 44).contentShape(.rect)
                            }
                        } actions: {
                            actions(entry)
                        } footer: {
                            if let findTeam, let game = CommunityGame(rawValue: entry.game) {
                                FindTeamButton(game: game) {
                                    // The chosen card need not be the first visible row on iPad.
                                    if savedOnly { savedAnchor.wrappedValue = entry.id }
                                    else { anchor = entry.id }
                                    playback.stop()
                                    findTeam(game)
                                }
                            }
                            if model.retryChange?.id == entry.id {
                                Label(model.message ?? "Change not saved", systemImage: "exclamationmark.circle")
                                    .font(.callout).foregroundStyle(NexusTheme.danger)
                                Button("Retry change") {
                                    let change = model.retryChange
                                    model.retry()
                                    if change?.action == .save && model.retryChange == nil { confirmations += 1 }
                                }
                            }
                        }
                        .id(entry.id)
                    }
                }
            }
        }
        .navigationTitle("Reels")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: all.map(\.id), initial: true) { _, ids in
            order.reconcile(all)
            playback.retain(available: Set(ids))
            // An opening sheet has no catalogue yet. Its empty first
            // layout is not evidence that a previously seen clip was removed.
            if model.loaded { positions.retain(Set(ids)) }
        }
        .onChange(of: savedOnly) { _, _ in playback.stop() }
        .onChange(of: playback.selection) { previous, next in
            if previous != next && defaultMuted { muted = true }
        }
        .onChange(of: StudioMediaFocus.shared.voiceActive) { _, entered in
            if entered { playback.stop(); muted = true }
        }
        .onChange(of: route?.id) { _, _ in playback.stop() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { playback.stop() } }
        .sensoryFeedback(.success, trigger: confirmations)
        .foregroundStyle(NexusTheme.text)
        .background(NexusTheme.background)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Prepare a clip", systemImage: "plus") { route = .draft }
                    .accessibilityIdentifier("reels.draft")
            }
        }
        .studioSheet(item: $route) { destination in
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
        .onAppear { shown = true; if model.retryChange == nil { model.load() } }
        .onDisappear { shown = false; playback.stop() }
        .onChange(of: defaultMuted) { _, value in muted = value }
    }

    @ViewBuilder
    private func actions(_ entry: GamingHighlight) -> some View {
        let liked = model.interactions.liked.contains(entry.id)
        let saved = model.interactions.saved.contains(entry.id)
        Button {
            model.toggle(.like, id: entry.id)
        } label: {
            Label("\(entry.sampleLikes + (liked ? 1 : 0))", systemImage: liked ? "heart.fill" : "heart")
                .frame(minWidth: 44, minHeight: 44)
                .foregroundStyle(liked ? NexusTheme.danger : NexusTheme.text)
                .contentTransition(reduceMotion || quiet ? .identity : .symbolEffect(.replace))
                .animation(reduceMotion || quiet ? nil : .easeOut(duration: 0.18), value: liked)
        }
        .disabled(model.retryChange != nil)
        .accessibilityLabel(liked ? "Unlike \(entry.title)" : "Like \(entry.title)")
        .accessibilityValue("\(entry.sampleLikes + (liked ? 1 : 0)) sample likes")
        .accessibilityAddTraits(liked ? .isSelected : [])
        .accessibilityIdentifier("clip.like." + entry.id)
        .frame(minHeight: 44)
        SaveHighlightButton(clip: entry, saved: saved, pending: false) {
            model.toggle(.save, id: entry.id)
            if model.retryChange == nil { confirmations += 1 }
        }
        .disabled(model.retryChange != nil)
        Button { route = .comments(entry) } label: {
            ReelActionLabel(title: "Discuss", symbol: "bubble.left")
        }
        .accessibilityIdentifier("clip.discuss." + entry.id)
    }
}

extension EnvironmentValues {
    @Entry var studioReelLayout: ReelLayout? = nil
    @Entry var reelActions = ReelActions.regular
}

/// Children report a Boolean, never a stream of positions while scrolling.
private struct TallReel: PreferenceKey {
    nonisolated static let defaultValue = false
    nonisolated static func reduce(value: inout Bool, nextValue: () -> Bool) {
        let next = nextValue()
        value = value || next
    }
}

/// Snap one item at a time only when the complete composition can fit.
/// VoiceOver, large type, rotation and short split windows get natural scrolling.
struct StudioReelDeck<Content: View>: View {
    @Binding var anchor: String?
    @ViewBuilder var content: () -> Content
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityVoiceOverEnabled) private var spoken
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.nexusQuietMotion) private var quiet

    @State private var hasTallCard = false

    var body: some View {
        GeometryReader { layout in
            let plan = ReelLayout(width: Double(layout.size.width), height: Double(layout.size.height),
                                  largeType: type >= .xLarge, naturalScrolling: spoken || reduced || quiet)
            ScrollView(.vertical) {
                LazyVStack(spacing: 16) {
                    content()
                }
                .scrollTargetLayout()
                .frame(maxWidth: 680).frame(maxWidth: .infinity)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .environment(\.studioReelLayout, plan)
                .environment(\.reelActions, plan.actions)
            }
            .onPreferenceChange(TallReel.self) { hasTallCard = $0 }
            .scrollTargetBehavior(StudioPaging(snap: plan.pageHeight != nil && !hasTallCard))
            .scrollPosition(id: $anchor, anchor: .top)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private struct StudioPaging: ScrollTargetBehavior {
        let snap: Bool
        nonisolated func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
            guard snap else { return }
            let alignment = ViewAlignedScrollTargetBehavior(limitBehavior: .alwaysByOne, anchor: .top)
            alignment.updateTarget(&target, context: context)
        }
    }
}

/// Controls occupy their own part of the stage. Fitting the complete picture
/// retains the HUD and action on wide gameplay. The native player owns seeking.
struct HighlightCard<Media: View, Creator: View, Actions: View, Footer: View>: View {
    let result: RankedHighlight
    let canReport: Bool
    let reportAction: () -> Void
    let shareInInbox: (() -> Void)?
    @ViewBuilder let media: () -> Media
    @ViewBuilder let creator: () -> Creator
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let footer: () -> Footer
    @State private var expanded = false
    @State private var showingOptions = false
    @Environment(\.reelActions) private var controls
    @Environment(\.studioReelLayout) private var layout
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.nexusQuietMotion) private var quiet

    var body: some View {
        let clip = result.entry
        VStack(alignment: .leading, spacing: 0) {
            media()
                .frame(maxWidth: .infinity)
                .background(Color.black)
            VStack(alignment: .leading, spacing: 8) {
                StudioPair {
                    creator().font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                } second: {
                    Text(clip.game).font(.caption.bold()).foregroundStyle(NexusTheme.accent)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(NexusTheme.raised, in: Capsule())
                }
                Text(clip.title).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("clip.title." + clip.id)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !clip.summary.isEmpty {
                    Text(clip.summary).font(.subheadline).foregroundStyle(NexusTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !clip.breakdown.isEmpty {
                    DisclosureGroup("Play breakdown", isExpanded: $expanded) {
                        Text(clip.breakdown).font(.body)
                            .fixedSize(horizontal: false, vertical: true).padding(.vertical, 8)
                        if !result.match.reasons.isEmpty {
                            Text(result.match.reasons.joined(separator: " · "))
                                .font(.footnote).foregroundStyle(NexusTheme.secondary)
                        }
                    }
                    .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                    .accessibilityIdentifier("clip.breakdown." + clip.id)
                }
                if layout?.cardHeight != nil { Spacer(minLength: 0) }
                Divider()
                let row = controls == .stacked
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                    : AnyLayout(HStackLayout(spacing: 8))
                row {
                    actions()
                    if canReport {
                        moreButton
                    } else if let shareInInbox {
                        Button(action: shareInInbox) {
                            ReelActionLabel(title: "Share", symbol: "square.and.arrow.up")
                        }
                        .accessibilityIdentifier("clip.share." + clip.id)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                if canReport && showingOptions { optionsPanel }
                footer()
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 16)
        }
        .frame(maxWidth: 680, minHeight: layout?.cardHeight.map { CGFloat($0) }, alignment: .topLeading)
        .foregroundStyle(NexusTheme.text)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .nexusSurface(cornerRadius: 22)
        .background {
            if let pageHeight = layout?.pageHeight {
                GeometryReader { bounds in
                    Color.clear.preference(key: TallReel.self,
                        value: ReelLayout.overflows(Double(bounds.size.height), page: pageHeight))
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .animation(NexusMotion.response(reduced: reduced || quiet), value: expanded)
        .onChange(of: clip.id) { _, _ in showingOptions = false }
        .onChange(of: canReport) { _, allowed in if !allowed { showingOptions = false } }
        .onDisappear { showingOptions = false }
    }

    private func openReport() {
        guard canReport else { return }
        showingOptions = false
        reportAction()
    }

    // A single native button owns the entire pill. No long press or Menu presentation.
    private var moreButton: some View {
        Button {
            showingOptions.toggle()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 23, weight: .heavy))
                    .accessibilityHidden(true)
                if controls != .compact {
                    Text(showingOptions ? "Less" : "More").font(.subheadline.bold())
                }
            }
            .padding(.horizontal, 10)
            .frame(minWidth: 60, minHeight: 52)
            .foregroundStyle(showingOptions ? NexusTheme.onAccent : NexusTheme.accent)
            .background(showingOptions ? NexusTheme.accent : NexusTheme.raised, in: Capsule())
            .overlay {
                Capsule().strokeBorder(NexusTheme.accent, lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More highlight actions")
        .accessibilityValue(showingOptions ? "Expanded" : "Collapsed")
        .accessibilityHint("Shows or hides report and share actions below.")
        .accessibilityIdentifier("clip.more." + result.entry.id)
    }

    private var optionsPanel: some View {
        let clip = result.entry
        return VStack(spacing: 0) {
            Button(action: openReport) {
                optionLabel("Report highlight", symbol: "flag")
            }
            .accessibilityLabel("Report highlight")
            .accessibilityIdentifier("clip.reportExpanded." + clip.id)
            Divider()
            if let shareInInbox {
                Button {
                    showingOptions = false
                    shareInInbox()
                } label: {
                    optionLabel("Share in Inbox", symbol: "square.and.arrow.up")
                }
                .accessibilityIdentifier("clip.share." + clip.id)
            } else {
                ShareLink(item: "\(clip.title) · \(clip.game)\n\(clip.summary)") {
                    optionLabel("Share play summary", symbol: "square.and.arrow.up")
                }
                .accessibilityIdentifier("clip.shareSummary." + clip.id)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .background(NexusTheme.raised, in: RoundedRectangle(cornerRadius: 16))
    }

    private func optionLabel(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .labelStyle(.titleAndIcon)
            .font(.body.weight(.semibold))
            .foregroundStyle(NexusTheme.text)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(.rect)
    }
}

struct ReelActionLabel: View {
    let title: String
    let symbol: String
    @Environment(\.reelActions) private var layout

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).accessibilityHidden(true)
            if layout.namesVisible { Text(title).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }
}

struct FindTeamButton: View {
    let game: CommunityGame
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: "person.2.fill").accessibilityHidden(true)
                Text("Find \(game.rawValue) teammates")
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "arrow.forward")
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(StudioAction())
        .accessibilityIdentifier("clip.find." + game.rawValue)
        .accessibilityHint("Opens Play filtered to this game. No seat is reserved.")
    }
}

struct SaveHighlightButton: View {
    let clip: GamingHighlight
    let saved: Bool
    let pending: Bool
    let action: () -> Void
    @Environment(\.reelActions) private var layout
    @Environment(\.nexusQuietMotion) private var quiet
    @State private var lastActivation: ContinuousClock.Instant?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            let now = ContinuousClock.now
            if let lastActivation, now - lastActivation < .milliseconds(260) { return }
            self.lastActivation = now
            action()
        } label: {
            HStack(spacing: 6) {
                if pending { ProgressView().controlSize(.small) }
                else {
                    Image(systemName: saved ? "bookmark.fill" : "bookmark")
                        .contentTransition(reduceMotion || quiet ? .identity : .symbolEffect(.replace))
                }
                if layout != .compact {
                    Text(pending ? "Saving" : saved ? "Saved" : "Save").font(.subheadline.bold())
                }
            }
            .frame(minWidth: layout == .compact ? 44 : 84, minHeight: 44)
            .contentShape(.rect)
            .foregroundStyle(saved ? NexusTheme.accent : NexusTheme.text)
            .animation(NexusMotion.response(reduced: reduceMotion || quiet), value: saved)
        }
        .disabled(pending)
        .accessibilityIdentifier("clip.save." + clip.id)
        .accessibilityLabel((saved ? "Remove bookmark for " : "Bookmark ") + clip.title)
        .accessibilityValue(pending ? "Saving" : saved ? "Saved" : "Not saved")
        .accessibilityAddTraits(saved ? .isSelected : [])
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
            .nexusReadingColumn()
            .navigationTitle("Creator profile")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
