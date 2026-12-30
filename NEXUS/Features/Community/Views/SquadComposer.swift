import Foundation
import SwiftUI

struct SquadComposer: View {
    private let create: (SquadDraft) async throws -> Void
    private let membershipHint: String
    @State private var saving = false
    @State private var discard = false
    private var nameLength: Int { draft.title.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count }
    private var goalLength: Int { draft.goal.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count }
    private var hasText: Bool { nameLength > 0 || goalLength > 0 }
    private var ready: Bool { (3...50).contains(nameLength) && (5...200).contains(goalLength) }
    @Environment(\.dismiss) private var dismiss
    @State private var draft: SquadDraft
    @State private var problem: String?

    init(model: CommunityViewModel) {
        create = { _ = try model.createSquad($0) }
        membershipHint = "Your persona takes the first seat. Squad members can enter the linked local voice room."
        let p = model.profile
        _draft = State(initialValue: SquadDraft(game: p.favouriteGames.sorted { $0.rawValue < $1.rawValue }.first ?? .rocketLeague,
                                               rank: p.rank, language: p.preferredLanguage, style: p.playStyle))
    }

    init(draft: SquadDraft, create: @escaping (SquadDraft) async throws -> Void) {
        _draft = State(initialValue: draft)
        self.create = create
        membershipHint = "You take the first seat. Players can find your squad and join its lounge after taking a seat."
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    StudioHeading(symbol: "person.3.fill", eyebrow: draft.game.rawValue, title: "Find your teammates", detail: membershipHint)
                }.listRowBackground(NexusTheme.surface)
                Section("Squad brief") {
                    TextField("Squad name", text: $draft.title)
                        .accessibilityIdentifier("squad.create.title")
                    TextField("What will the squad play or practise?", text: $draft.goal, axis: .vertical)
                        .lineLimit(2...4)
                        .accessibilityIdentifier("squad.create.goal")
                    Text("Name \(nameLength) / 50 · Goal \(goalLength) / 200")
                        .font(.footnote.monospacedDigit()).foregroundStyle(NexusTheme.secondary)
                    if !ready { Text("Use at least 3 characters for the name and 5 for your goal.").font(.footnote) }
                }
                Section("Recruitment") {
                    Picker("Game", selection: $draft.game) {
                        ForEach(CommunityGame.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Play region", selection: $draft.region) {
                        Text("No preference").tag(SquadRegion?.none)
                        ForEach(SquadRegion.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                    }
                    Picker("Rank", selection: $draft.rank) {
                        ForEach(CommunityRank.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Language", selection: $draft.language) {
                        ForEach(CommunityLanguage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Play style", selection: $draft.style) {
                        ForEach(PlayStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Stepper("Seats: \(draft.capacity)", value: $draft.capacity, in: 2...16)
                }
                Section {
                    if saving { ProgressView("Creating squad") }
                    if let problem { Text(problem).foregroundStyle(NexusTheme.danger) }
                }
            }
            .disabled(saving)
            .scrollDismissesKeyboard(.interactively)
            .interactiveDismissDisabled(saving || hasText)
            .confirmationDialog("Discard your squad details?", isPresented: $discard, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
            .nexusReadingColumn()
            .navigationTitle("Create squad")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { if hasText { discard = true } else { dismiss() } }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        guard !saving else { return }
                        saving = true
                        Task {
                            defer { saving = false }
                            do { try await create(draft); dismiss() }
                            catch { problem = error.localizedDescription }
                        }
                    }.disabled(saving || !ready).accessibilityIdentifier("squad.create.save")
                }
            }
        }
    }
}

struct TeammateListView: View {
    let model: CommunityViewModel
    let preferences: NexusPreferences
    let discoverable: (String) -> Bool
    var openConversation: ((String) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let peers = model.teammates(using: preferences, discoverable: discoverable)
        List {
            if peers.isEmpty {
                ContentUnavailableView("No visible teammates", systemImage: "person.2",
                                       description: Text("Discoverable local personas appear here."))
            } else {
                Section("Discoverable demo personas") {
                    ForEach(peers) { peer in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("@" + peer.profile.username).font(.headline)
                            Text(peer.profile.favouriteGames.map(\.rawValue).sorted().joined(separator: " · "))
                            if !peer.reasons.isEmpty {
                                Text(peer.reasons.joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(NexusTheme.secondary)
                            }
                            if let openConversation {
                                Button("Message \(peer.profile.username)") { openConversation(peer.id) }
                            }
                        }.padding(.vertical, 5)
                    }
                }
            }
        }
        .nexusReadingColumn()
        .navigationTitle("Teammates")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .onAppear(perform: model.refresh)
    }
}
