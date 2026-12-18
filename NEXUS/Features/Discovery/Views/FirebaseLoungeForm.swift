import AVFAudio
import Combine
import SwiftUI

@MainActor
struct FirebaseLoungeForm: View {
    private struct Subscription: Equatable {
        let room: String
        let revision = UUID()
    }

    private struct Partner: Identifiable { let id: String; let label: String; let room: String }
    @State private var partner: Partner?

    let model: FirebaseWorkspaceModel
    let onReport: (LoungeReportTarget) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var room = ""
    @State private var subscription: Subscription?
    @State private var status = LoungeSubscriptionState.connecting
    @State private var failure: String?
    @State private var labels: [String: Int] = [:]
    @State private var nextLabel = 1
    @State private var handles: [String: String] = [:]
    @State private var squadTitle: String?
    @State private var membershipFeedback = 0
    @State private var suspensionEnd: Date?
    @State private var roomNotice: String?
    @State private var leaveRequest: Subscription?

    init(model: FirebaseWorkspaceModel, initialRoom: String = "", onReport: @escaping (LoungeReportTarget) -> Void) {
        self.model = model
        self.onReport = onReport
        _room = State(initialValue: initialRoom)
        _subscription = State(initialValue: initialRoom.isEmpty ? nil : Subscription(room: initialRoom))
    }

    private var active: Subscription? { scenePhase == .active ? subscription : nil }
    private var cleanRoom: String { room.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Section {
            if let subscription, FirebaseSquadCatalog.squad(forRoom: subscription.room) != nil {
                Label(squadTitle ?? "Squad lounge", systemImage: "waveform.circle.fill")
                    .font(.title3.bold()).foregroundStyle(NexusTheme.text)
            } else {
                TextField("Room ID", text: $room).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            if subscription == nil || failure != nil {
                Button(failure == nil ? "Preview lounge" : "Reconnect") {
                    failure = nil
                    status = .connecting
                    subscription = Subscription(room: cleanRoom)
                    model.clearMessage()
                }.disabled(cleanRoom.isEmpty)
            } else {
                Button("Change lounge") { clear(); room = "" }
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.circle").foregroundStyle(NexusTheme.danger)
            } else if let subscription {
                switch status {
                case .connecting: ProgressView("Connecting to room")
                case .reconnecting: ProgressView("Connection interrupted. Reconnecting…")
                case .live(let roster):
                    LabeledContent("Members", value: "\(roster.members.count)")
                    if roster.members.isEmpty {
                        Text("This room has no members yet.").foregroundStyle(.secondary)
                    } else {
                        if roster.joined {
                            Label("You · Mic off", systemImage: "mic.slash.fill")
                                .font(.headline).foregroundStyle(NexusTheme.accent)
                            if labels.isEmpty { Text("Waiting for another member to join.").foregroundStyle(.secondary) }
                        }
                        ForEach(labels.keys.sorted { labels[$0, default: 0] < labels[$1, default: 0] }.prefix(20), id: \.self) { uid in
                            let name = handles[uid] ?? "Member \(labels[uid, default: 0])"
                            if roster.joined {
                                HStack {
                                    Button {
                                        partner = Partner(id: uid, label: name, room: subscription.room)
                                    } label: { Label("Voice with \(name)", systemImage: "waveform") }
                                    Spacer()
                                    Menu {
                                        Button("Report \(name)", systemImage: "flag") {
                                            onReport(LoungeReportTarget(room: subscription.room, memberUID: uid, label: name))
                                        }
                                    } label: { Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44) }
                                    .accessibilityLabel("Options for \(name)")
                                }.buttonStyle(.borderless)
                            } else {
                                Label(name, systemImage: "person")
                            }
                        }
                        if labels.count > 20 { Text("Showing 20 other members.").font(.footnote).foregroundStyle(.secondary) }
                    }
                    if let end = suspensionEnd, end > .now {
                        TimelineView(.explicit([Date.now, end])) { tick in
                            if tick.date < end {
                                Label(LoungeSuspension(endsAt: end).localizedDescription, systemImage: "clock")
                                    .foregroundStyle(NexusTheme.danger)
                            }
                        }
                    }
                    if let roomNotice { Text(roomNotice).foregroundStyle(.secondary) }
                    Button(roster.joined ? "Leave lounge" : "Join lounge") {
                        if roster.joined { leaveRequest = subscription }
                        else { changeMembership(true, watching: subscription) }
                    }.buttonStyle(.borderedProminent)
                        .tint(roster.joined ? NexusTheme.danger : NexusTheme.accent)
                        .foregroundStyle(NexusTheme.onAccent)
                }
            }
        } footer: {
            Text("Join the room, then select each other for voice on the same Wi-Fi. You start muted. Closing voice stops audio. Leave removes your room membership.")
        }
        .sensoryFeedback(.success, trigger: membershipFeedback)
        .task(id: subscription) {
            squadTitle = nil
            guard let room = subscription?.room, let id = FirebaseSquadCatalog.squad(forRoom: room) else { return }
            if FirebaseSquadCatalog.isCustom(id) {
                let details = try? await FirebaseSquadDirectory(account: model.account).listing(id)
                if !Task.isCancelled { squadTitle = details?.title }
            } else {
                squadTitle = LobbyMatch.catalog(using: SquadPreferences().matching).first { $0.lobby.id == id }?.lobby.title
            }
        }
        .task(id: labels.keys.sorted()) {
            var results: [String: String] = [:]
            let cards = FirebaseGamerCards(account: model.account)
            for uid in labels.keys.sorted().prefix(20) {
                if let profile = try? await cards.read(uid) { results[uid] = "@" + profile.card.handle }
                if Task.isCancelled { return }
            }
            handles = results
        }
        .confirmationDialog("Leave this lounge?", isPresented: Binding(
            get: { leaveRequest != nil }, set: { if !$0 { leaveRequest = nil } }),
            titleVisibility: .visible, presenting: leaveRequest) { watching in
                Button("Leave lounge", role: .destructive) { changeMembership(false, watching: watching) }
                Button("Stay in lounge", role: .cancel) {}
            } message: { _ in Text("If you joined through a squad, you’ll keep your seat.") }
        .sheet(item: $partner) { member in
            NavigationStack {
                LoungeVoiceView(account: model.account, room: member.room, displayTitle: squadTitle, peer: member.id, label: member.label,
                                onSuspension: { suspensionEnd = $0 }) {
                    roomNotice = "You left this room."
                    partner = nil
                }
                    .navigationTitle("Voice lounge").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close voice") { partner = nil } } }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background && partner != nil {
                partner = nil
                roomNotice = "Voice paused in the background. Select a member to reconnect."
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            if let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               AVAudioSession.InterruptionType(rawValue: raw) == .began, partner != nil {
                partner = nil
                roomNotice = "Audio was interrupted. Select a member to reconnect."
            }
        }
        .onChange(of: room) { _, _ in clear() }
        .task(id: active) {
            guard let watching = active else { return }
            do {
                try await FirebaseLoungeService(account: model.account).observe(room: watching.room) { change in
                    guard active == watching else { return }
                    status = change
                    if case .live(let roster) = change {
                        updateLabels(roster)
                        if let partner, !roster.joined || !roster.members.contains(partner.id) {
                            roomNotice = roster.joined ? "\(partner.label) left the room. You’re still a member." : "You left this room."
                            self.partner = nil
                        }
                    } else if change == .reconnecting { partner = nil }
                }
            } catch is CancellationError {
                if model.account.identity == nil { model.endSession() }
            } catch IdentityIssue.signInAgain {
                if active == watching { model.endSession() }
            } catch {
                guard active == watching, !Task.isCancelled else { return }
                partner = nil
                failure = error.localizedDescription
            }
        }
    }

    private func changeMembership(_ joined: Bool, watching: Subscription) {
        guard subscription == watching else { return }
        model.perform {
            roomNotice = nil
            do {
                try await FirebaseLoungeService(account: model.account).setJoined(joined, room: watching.room)
                guard subscription == watching else { return nil }
                membershipFeedback += 1
                if joined { suspensionEnd = nil }
                roomNotice = joined ? "You joined this room. Your microphone is off." : "You left this room."
            } catch let restriction as LoungeSuspension {
                if subscription == watching { suspensionEnd = restriction.endsAt }
            }
            return nil
        }
    }

    private func clear() {
        partner = nil
        subscription = nil
        leaveRequest = nil
        roomNotice = nil
        suspensionEnd = nil
        status = .connecting
        failure = nil
        labels.removeAll()
        handles.removeAll()
        nextLabel = 1
        model.clearMessage()
    }

    private func updateLabels(_ roster: LoungeRoster) {
        let others = roster.members.subtracting([roster.currentUser])
        labels = labels.filter { others.contains($0.key) }
        for member in others.sorted() where labels[member] == nil {
            labels[member] = nextLabel
            nextLabel += 1
        }
    }
}
