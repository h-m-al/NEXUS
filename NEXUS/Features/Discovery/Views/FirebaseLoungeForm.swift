import SwiftUI

@MainActor
struct FirebaseLoungeForm: View {
    private struct Subscription: Equatable {
        let room: String
        let revision = UUID()
    }

    let model: FirebaseWorkspaceModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var room = ""
    @State private var subscription: Subscription?
    @State private var status = LoungeSubscriptionState.connecting
    @State private var failure: String?
    @State private var labels: [String: Int] = [:]
    @State private var nextLabel = 1

    init(model: FirebaseWorkspaceModel, initialRoom: String = "") {
        self.model = model
        _room = State(initialValue: initialRoom)
        _subscription = State(initialValue: initialRoom.isEmpty ? nil : Subscription(room: initialRoom))
    }

    private var active: Subscription? { scenePhase == .active ? subscription : nil }
    private var cleanRoom: String { room.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Section {
            TextField("Room ID", text: $room).textInputAutocapitalization(.never).autocorrectionDisabled()
            if subscription == nil || failure != nil {
                Button(failure == nil ? "Watch room" : "Reconnect") {
                    failure = nil
                    status = .connecting
                    subscription = Subscription(room: cleanRoom)
                    model.clearMessage()
                }.disabled(cleanRoom.isEmpty)
            } else {
                Button("Stop watching") { clear() }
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
                        if roster.joined { Label("You", systemImage: "person.fill") }
                        ForEach(Array(labels.values.sorted().prefix(20)), id: \.self) { number in
                            Label("Member \(number)", systemImage: "person")
                        }
                        if labels.count > 20 { Text("Showing 20 other members.").font(.footnote).foregroundStyle(.secondary) }
                    }
                    Button(roster.joined ? "Leave room" : "Join room") {
                        model.perform {
                            try await FirebaseLoungeService(account: model.account).setJoined(!roster.joined, room: subscription.room)
                            return nil
                        }
                    }
                }
            }
        } footer: {
            Text("Membership updates while you watch. Other members appear with numbered labels. Leaving removes your membership; closing this screen stops updates. Audio is unavailable.")
        }
        .onChange(of: room) { _, _ in clear() }
        .task(id: active) {
            guard let watching = active else { return }
            do {
                try await FirebaseLoungeService(account: model.account).observe(room: watching.room) { change in
                    guard active == watching else { return }
                    status = change
                    if case .live(let roster) = change { updateLabels(roster) }
                }
            } catch is CancellationError {
                if model.account.identity == nil { model.endSession() }
            } catch IdentityIssue.signInAgain {
                if active == watching { model.endSession() }
            } catch {
                guard active == watching, !Task.isCancelled else { return }
                failure = error.localizedDescription
            }
        }
    }

    private func clear() {
        subscription = nil
        status = .connecting
        failure = nil
        labels.removeAll()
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
