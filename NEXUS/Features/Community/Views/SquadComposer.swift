import SwiftUI

struct SquadComposer: View {
    private let create: (SquadDraft) async throws -> Void
    private let membershipHint: String
    @State private var saving = false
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
                Section("Squad brief") {
                    TextField("Squad name", text: $draft.title)
                    TextField("What will the squad play or practise?", text: $draft.goal, axis: .vertical)
                        .lineLimit(2...4)
                }
                Section("Recruitment") {
                    Picker("Game", selection: $draft.game) {
                        ForEach(CommunityGame.allCases, id: \.self) { Text($0.rawValue).tag($0) }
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
                    Text(membershipHint)
                        .foregroundStyle(.secondary)
                    if let problem { Text(problem).foregroundStyle(NexusTheme.danger) }
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .navigationTitle("Create squad")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        guard !saving else { return }
                        saving = true
                        Task {
                            defer { saving = false }
                            do { try await create(draft); dismiss() }
                            catch { problem = error.localizedDescription }
                        }
                    }.disabled(saving)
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
                                Text("\(peer.score) match points · \(peer.reasons.joined(separator: " · "))")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            if let openConversation {
                                Button("Message \(peer.profile.username)") { openConversation(peer.id) }
                            }
                        }.padding(.vertical, 5)
                    }
                }
            }
        }
        .navigationTitle("Teammates")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .onAppear(perform: model.refresh)
    }
}
