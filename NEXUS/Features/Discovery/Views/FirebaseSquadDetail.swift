import SwiftUI

@MainActor
struct FirebaseSquadDetail: View {
    let model: FirebaseWorkspaceModel
    let squad: GameLobby
    let back: () -> Void
    let openRoom: (String) -> Void
    @State private var membership: FirebaseSquadMembership.Roster?
    @State private var promoted = false
    @State private var queueIssue: String?
    @Environment(\.scenePhase) private var phase
    private var service: FirebaseSquadMembership { FirebaseSquadMembership(account: model.account) }
    private var roomID: String { LoungeRoom.squad(squad).id }

    var body: some View {
        Section(squad.title) {
            Text(squad.goal)
            LabeledContent("Game", value: squad.game.rawValue)
            LabeledContent("Language", value: squad.language.rawValue)
            if let membership {
                LabeledContent("Players", value: "\(membership.count) / \(squad.capacity)")
                if membership.joined {
                    Label(promoted ? "A seat opened up. You’re in!" : "You have a seat", systemImage: "person.fill.checkmark")
                    Button("Open squad lounge") {
                        model.perform {
                            let current = try await service.roster(squad.id)
                            self.membership = current
                            guard current.joined else { return "Your seat is no longer active." }
                            openRoom(roomID)
                            return nil
                        }
                    }
                    Button("Leave squad", role: .destructive) {
                        model.perform {
                            promoted = false
                            self.membership = try await service.leave(squad.id, lounge: roomID)
                            return "You left the squad and its lounge."
                        }
                    }
                } else if let position = membership.position {
                    Label("Waitlist position #\(position) of \(membership.waitingCount)", systemImage: "clock")
                    Button("Leave waitlist") {
                        model.perform {
                            self.membership = try await service.withdraw(squad.id)
                            return "You left the waitlist."
                        }
                    }
                } else if membership.count < squad.capacity {
                    Button("Join squad") {
                        model.perform {
                            self.membership = try await service.join(squad.id)
                            return "You joined the squad."
                        }
                    }
                } else {
                    Text("This squad is full.").foregroundStyle(.secondary)
                    Button("Join waitlist") {
                        model.perform {
                            self.membership = try await service.wait(squad.id)
                            return nil
                        }
                    }
                }
            }
            if let queueIssue { Text(queueIssue).foregroundStyle(NexusTheme.danger) }
            Button("Refresh members", action: refresh)
            Button("Back to squads", action: back)
        }.task(id: squad.id) { refresh() }
        .sensoryFeedback(.success, trigger: promoted) { _, new in new }
        .task(id: membership?.position != nil && phase == .active) {
            guard phase == .active, membership?.position != nil else { return }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(5))
                    guard !model.busy else { continue }
                    let actual = try await service.roster(squad.id)
                    guard !Task.isCancelled, !model.busy, membership?.position != nil else { continue }
                    membership = actual
                    promoted = actual.joined
                    queueIssue = nil
                    if actual.position == nil { return }
                } catch is CancellationError { return }
                catch { if !Task.isCancelled { queueIssue = "Couldn’t update your place. Retrying…" } }
            }
        }
    }

    private func refresh() {
        model.perform {
            membership = try await service.roster(squad.id)
            queueIssue = nil
            return nil
        }
    }
}
